import std/atomics
import std/options
import std/tables

import pkg/thetos/atom

import ./buildmode
import ./oncecell
import ./aat/morx
import ./buffer
import ./draw
import ./feature
import ./normalize
import ./scale
import ./sfnt
import ./tag
import ./variations
import ./ot/coverage
import ./ot/gpos
import ./ot/gsub
import ./ot/kern
import ./ot/plan

export scale
export sfnt
export draw
export variations

# Shaping hot path: optimized builds drop runtime checks here (see
# buildmode.nim). Indexes stay guarded explicitly.
when uncheckedShaping:
  # Wrapping signed overflow, not C undefined behavior, in position math.
  {.localPassC: "-fwrapv".}
  {.push checks: off.}

type
  LayoutTables = object
    # Layout tables parsed on first use. Table bytes never change and
    # parsing ignores the variation location (applied later from
    # `varCoords`), so every copy and thread shares one parse.
    gsub: OnceCell[Option[GsubData]]
    gpos: OnceCell[Option[GposData]]
    kern: OnceCell[Option[KernData]]
    morx: OnceCell[Option[MorxTable]]
    feat: OnceCell[Option[seq[FeatEntry]]]
    compiled: Atom[CompiledLayout]
    # Most recent feature schedule. Explicit plans retain their own.

  OutlineCacheKey = tuple[tag, location: int]

  ShaperState = object
    # Shared by every copy of a ShaperFont, on any thread. Only the
    # OnceCell and Atom fields change, and only through their atomics.
    glyphClasses: Option[ClassDef]
    defaultCoords: seq[float32]
    ttTag: int
    layout: LayoutTables

  ShaperFont* = object
    ## Shaper handle over a parsed font (HarfBuzz `hb_font_t` equivalent).
    ## Copies are O(1): they share the font bytes and parsed layout
    ## tables through atomically counted thetos containers, so a copy can
    ## be sent to another thread and used there. Decoded outlines and
    ## hinting state are cached per thread. Scale and variation
    ## coordinates belong to each copy: `setScale` and `setVariations`
    ## change only the copy they are called on.
    face: SfntFont
    # Keep the face paired with the shared layout and outline cache identity.
    unitsPerEm*: uint16
    ## Design units per em.
    scale*: Scale
    ## Active scale.
    state: Box[ShaperState]
    coords: Box[seq[float32]]
    location: int
    # Identifies `varCoords` in the outline caches: 0 for the default
    # location, a fresh number for each `setVariations` call.
    # TODO: FontFuncs overrides (custom nominal/metrics callbacks)

const
  maxCachedOutlines = 256
    # Glyphs per font and location, so CJK-sized fonts cannot grow a
    # cache without limit.
  maxOutlineCaches = 32 # Font and location pairs per thread.

var shaperTagCounter: Atomic[int]
  # Shared by every thread so fonts made on different threads never
  # share a tag, which keys the outline and hinting caches. Variation
  # locations draw from the same counter.

proc nextShaperTag(): int {.inline.} =
  shaperTagCounter.fetchAdd(1) + 1

template shared(f: ShaperFont): var ShaperState =
  f.state.sharedVar

proc isNil*(f: ShaperFont): bool {.inline.} =
  ## True for a default `ShaperFont` made without `newShaperFont`.
  f.state.isEmpty

proc font*(f: ShaperFont): lent SfntFont {.inline.} =
  ## Parsed face associated with this shaper's shared caches.
  f.face

proc ttTag*(f: ShaperFont): int {.inline.} =
  ## Stable identity of the shaper for the per-thread outline,
  ## interpreter and autohint caches, shared by its copies. (Raw pointer keys are unsafe: freed
  ## shapers' addresses get reused, aliasing unrelated fonts.)
  f.state.unsafeGet().ttTag

proc varCoords*(f: ShaperFont): lent seq[float32] {.inline.} =
  ## Normalized variation coordinates of this copy.
  if f.coords.isEmpty:
    return f.state.unsafeGet().defaultCoords
  f.coords.unsafeGet()

when uncheckedShaping:
  {.pop.}

proc readGlyphClasses(font: SfntFont): Option[ClassDef] =
  let gdef = font.tableData(tagFromStr("GDEF").toU32())
  if not gdef.ok or gdef.len < 12 or gdef.offset < 0 or
      gdef.offset > font.bytes.len - gdef.len or readU16(font.bytes, gdef.offset) != 1:
    return none(ClassDef)
  let classOffset = int(readU16(font.bytes, gdef.offset + 4))
  if classOffset >= 12:
    let classes = parseClassDef(
      font.bytes.toOpenArray(gdef.offset, gdef.offset + gdef.len - 1), classOffset
    )
    if not classes.isNone:
      return some(classes)

when uncheckedShaping:
  {.push checks: off.}

proc newShaperFont*(font: SfntFont): ShaperFont =
  ## Creates a shaper handle over a parsed font. Shapers made by separate
  ## calls share the font bytes but not their caches.
  ShaperFont(
    face: font,
    unitsPerEm: font.unitsPerEm,
    scale: identityScale(int32(font.unitsPerEm)),
    state: box(
      ShaperState(
        glyphClasses: readGlyphClasses(font),
        defaultCoords: newSeq[float32](font.fvarAxes.len),
        ttTag: nextShaperTag(),
      )
    ),
  )

proc glyphClasses*(f: ShaperFont): lent Option[ClassDef] {.inline.} =
  ## Font-defined GDEF glyph classes, when the font supplies a class table.
  f.state.unsafeGet().glyphClasses

proc cachedGsub*(f: ShaperFont): lent Option[GsubData] =
  ## GSUB parsed once per shaper and shared by its copies (full-table
  ## parse costs milliseconds on large fonts; `shape` used to pay it on
  ## every call).
  f.shared.layout.gsub.getOrPublish(parseGsub(f.font))[]

proc cachedGpos*(f: ShaperFont): lent Option[GposData] =
  ## Like `cachedGsub` for GPOS.
  f.shared.layout.gpos.getOrPublish(parseGpos(f.font))[]

proc preparedFor*(
    font: ShaperFont,
    tags: LayoutTags,
    features: openArray[Feature],
    preferred: CompiledLayout = default(CompiledLayout),
): CompiledLayout =
  let gsub {.cursor.} = font.cachedGsub()
  let gpos {.cursor.} = font.cachedGpos()
  if preferred.matches(gsub, gpos, tags, features):
    return preferred
  let last = font.shared.layout.compiled.load()
  if last.matches(gsub, gpos, tags, features):
    return last
  result = compileLayout(gsub, gpos, tags, features)
  font.shared.layout.compiled.store(result)

proc cachedKern*(f: ShaperFont): lent Option[KernData] =
  ## Like `cachedGsub` for `kerx` or `kern` (parsed only when a
  ## kern feature is requested and GPOS supplied no kern for the script).
  ## Borrowed from the shared cache, so shaping does not copy kern pairs.
  f.shared.layout.kern.getOrPublish(parseKern(f.font))[]

const
  TagMorx = 0x6D6F7278u32
  TagFeat = 0x66656174u32

proc parseMorx(font: SfntFont): Option[MorxTable] =
  let t = font.tableData(TagMorx)
  if t.ok:
    let m = parseMorxTable(font.bytes, t.offset, t.len)
    if m.ok:
      return some(m)

proc parseFeat(font: SfntFont): Option[seq[FeatEntry]] =
  let t = font.tableData(TagFeat)
  if t.ok:
    return some(parseFeat(font.bytes, t.offset, t.len))

proc cachedMorx*(f: ShaperFont): lent Option[MorxTable] =
  ## Like `cachedGsub` for the AAT `morx` table. Borrowed from the shared
  ## cache, so shaping does not copy the parsed state tables.
  f.shared.layout.morx.getOrPublish(parseMorx(f.font))[]

proc cachedFeat*(f: ShaperFont): lent Option[seq[FeatEntry]] =
  ## Like `cachedGsub` for the AAT `feat` table.
  f.shared.layout.feat.getOrPublish(parseFeat(f.font))[]

proc setScale*(f: var ShaperFont, scale: int32) {.inline.} =
  ## Sets uniform scale from font units.
  f.scale = newScale(scale, scale, int32(f.unitsPerEm))

proc setScaleSeparate*(f: var ShaperFont, xScale, yScale: int32) {.inline.} =
  ## Sets separate horizontal and vertical scales.
  f.scale = newScale(xScale, yScale, int32(f.unitsPerEm))

proc setLocation(f: var ShaperFont, coords: sink seq[float32]) =
  f.coords = box(move coords)
  f.location = nextShaperTag()

proc setNormalizedCoords*(f: var ShaperFont, coords: openArray[float32]) =
  ## Sets the variation location of this copy from normalized
  ## coordinates, one per `fvar` axis. Other copies keep theirs.
  f.setLocation(@coords)

proc setVariations*(
    f: var ShaperFont, vars: openArray[tuple[tag: uint32, value: float32]]
) =
  ## Sets the variation location of this copy from user-space axis values.
  ## Unknown tags are ignored; unspecified axes reset to default. Other
  ## copies keep their location, and cached outlines stay apart per
  ## location.
  f.setLocation(normalizeCoords(f.font.fvarAxes, f.font.avarMaps, vars))

proc normalizedCoords*(f: ShaperFont): seq[float32] {.inline.} =
  ## Returns the normalized variation coordinates.
  f.varCoords

proc nominalGlyph*(f: ShaperFont, cp: uint32): Option[GlyphId] {.inline.} =
  ## Maps a codepoint to its nominal glyph.
  f.font.mapUnicode(cp)

proc nominalGlyphs*(f: ShaperFont, infos: var seq[GlyphInfo], first, last: int): int =
  ## Maps a range of codepoints, returning the mapped count.
  result = 0
  for i in first ..< last:
    if i < 0 or i >= infos.len:
      break
    let gid = f.nominalGlyph(infos[i].glyphId)
    if gid.isNone:
      break
    infos[i].setNormalizerGlyphIndex(gid.get.value)
    inc result

proc variationGlyph*(
    f: ShaperFont, base, selector: uint32
): Option[GlyphId] {.inline.} =
  ## Maps a base plus variation selector pair.
  f.font.mapUnicodeVariant(base, selector)

proc hAdvance*(f: ShaperFont, gid: GlyphId): int32 {.inline.} =
  ## Scaled horizontal advance with variation deltas.
  let base = f.font.hAdvance(gid.value) + f.font.hAdvanceDelta(gid.value, f.varCoords)
  f.scale.clampXAdvance(f.scale.scaleX(base))

proc vAdvance*(f: ShaperFont, gid: GlyphId): int32 =
  ## Scaled vertical advance with variation deltas.
  let base = f.font.vAdvance(gid.value) + f.font.vAdvanceDelta(gid.value, f.varCoords)
  let v = f.scale.clampYAdvance(f.scale.scaleY(base))
  if v == low(int32):
    high(int32)
  else:
    -v

proc hMetrics*(f: ShaperFont): tuple[ascender, descender, lineGap: int32] =
  ## Scaled horizontal metrics with MVAR deltas at the variation
  ## location.
  let c = f.varCoords
  let asc = f.font.hheaAscender() + f.font.mvarDelta(tagFromStr("hasc").toU32(), c)
  let desc = f.font.hheaDescender() + f.font.mvarDelta(tagFromStr("hdsc").toU32(), c)
  let gap = f.font.hheaLineGap() + f.font.mvarDelta(tagFromStr("hlgp").toU32(), c)
  (f.scale.scaleY(asc), f.scale.scaleY(desc), f.scale.scaleY(gap))

proc vMetrics*(f: ShaperFont): tuple[ascender, descender, lineGap: int32] =
  ## Scaled vertical metrics with MVAR deltas; zeros without vhea.
  if not f.font.hasVMetrics:
    return (0i32, 0i32, 0i32)
  let c = f.varCoords
  let asc = f.font.vheaAscender() + f.font.mvarDelta(tagFromStr("vasc").toU32(), c)
  let desc = f.font.vheaDescender() + f.font.mvarDelta(tagFromStr("vdsc").toU32(), c)
  let gap = f.font.vheaLineGap() + f.font.mvarDelta(tagFromStr("vlgp").toU32(), c)
  (f.scale.scaleY(asc), f.scale.scaleY(desc), f.scale.scaleY(gap))

var outlineCaches {.threadvar.}: OrderedTable[OutlineCacheKey, OutlineCache]
  # Decoded outlines stay with the thread that decoded them, like the
  # hinting caches: reads need no atomics, so threads drawing with copies
  # of one font never contend. Keyed by shaper and variation location.

proc clearThreadOutlineCaches*() =
  ## Releases the calling thread's cached outlines.
  reset(outlineCaches)

proc outlineCache(f: ShaperFont, create: bool): OutlineCache =
  let key: OutlineCacheKey = (f.ttTag, f.location)
  result = outlineCaches.getOrDefault(key)
  if result.isNil and create:
    if outlineCaches.len >= maxOutlineCaches:
      for oldest in outlineCaches.keys:
        outlineCaches.del(oldest)
        break
    result = newOutlineCache(maxCachedOutlines)
    outlineCaches[key] = result

proc hasCachedOutline*(f: ShaperFont, gid: GlyphId): bool =
  ## True when this thread caches the outline of `gid`, or the failure to
  ## decode it, at this copy's variation location.
  let cache = f.outlineCache(create = false)
  not cache.isNil and cache.items.hasKey(gid.value)

proc decodeOutline(
    f: ShaperFont, gid: GlyphId, cache: OutlineCache
): Option[GlyphOutline] =
  # Decodes once and caches the result, including failures.
  var b = OutlineBuilder()
  let ok = b.collectInto(
    proc(c: proc(op: DrawOp) {.closure.}): bool =
      f.font.drawGlyph(gid.value, c, f.varCoords)
  )
  result =
    if ok:
      some(b.finish())
    else:
      none(GlyphOutline)
  cacheStore(cache, gid.value, result)

proc drawGlyph*(f: ShaperFont, gid: GlyphId, cb: proc(op: DrawOp) {.closure.}): bool =
  ## Cached outline emission. Hits replay the stored outline; misses
  ## decode once and store the result (including failures). Each thread
  ## keeps its own cache per font and variation location.
  let cache = f.outlineCache(create = true)
  cache.items.withValue(gid.value, cached):
    if cached[].isNone:
      return false
    replayOutline(cached[].get, cb)
    return true
  let o = f.decodeOutline(gid, cache)
  if o.isNone:
    return false
  replayOutline(o.get, cb)
  true

proc glyphOutline*(f: ShaperFont, gid: GlyphId): Option[GlyphOutline] =
  ## Cached value outline.
  let cache = f.outlineCache(create = true)
  let (hit, v) = cacheLookup(cache, gid.value)
  if hit:
    return v
  f.decodeOutline(gid, cache)

proc glyphBoundsComputedCached*(
    f: ShaperFont, gid: GlyphId
): Option[tuple[xMin, yMin, xMax, yMax: int32]] =
  ## Outline bounds from the cache, decoding on miss.
  let o = f.glyphOutline(gid)
  if o.isNone:
    return none(tuple[xMin, yMin, xMax, yMax: int32])
  outlineBounds(o.get)

proc isVaried*(f: ShaperFont): bool =
  ## True when a non-default variation location is active.
  for v in f.varCoords:
    if v != 0.0f32:
      return true
  false

proc glyphExtents*(f: ShaperFont, gid: GlyphId): Option[GlyphExtents] =
  ## Scaled extents, preferring the header box over decoded bounds.
  if not f.isVaried() or not f.font.hasGvar():
    let b = f.font.glyphBoundsUnscaled(gid.value)
    if b.isSome:
      let (xMin, yMin, xMax, yMax) = b.get
      return some(
        f.scale.scaleExtents(
          GlyphExtents(
            xBearing: xMin, yBearing: yMax, width: xMax - xMin, height: yMin - yMax
          )
        )
      )
  # Header box unavailable (composite glyph or CFF outlines) or the
  # location is varied: fall back to the decoded outline bounds.
  # TODO: metric variations (HVAR/MVAR) for advances.
  let cb = f.glyphBoundsComputedCached(gid)
  if cb.isNone:
    return none(GlyphExtents)
  let (xMin, yMin, xMax, yMax) = cb.get
  some(
    f.scale.scaleExtents(
      GlyphExtents(
        xBearing: xMin, yBearing: yMax, width: xMax - xMin, height: yMin - yMax
      )
    )
  )

proc hasGlyph*(f: ShaperFont, cp: uint32): bool {.inline.} =
  ## True when the font maps the codepoint.
  f.nominalGlyph(cp).isSome

proc normalizeContextFor*(f: ShaperFont): NormalizeContext =
  ## Builds a normalize context bound to this font.
  let ff = f
  newNormalizeContext(
    nominalGlyph = proc(cp: uint32): Option[GlyphId] =
      ff.nominalGlyph(cp),
    nominalGlyphs = proc(infos: var seq[GlyphInfo], first, last: int): int =
      ff.nominalGlyphs(infos, first, last),
    variationGlyph = proc(base, selector: uint32): Option[GlyphId] =
      ff.variationGlyph(base, selector),
  )

when uncheckedShaping:
  {.pop.}
