## Per-size TrueType session: reconfigure-once, hint-many (Phase A3+).
##
## Ports the execution half of skrifa `HintInstance`: `reconfigure`
## runs `fpgm` once and `prep` per size (persisting CVT/storage/
## definitions/retained graphics/twilight into the session, exactly
## like FreeType), and `hintGlyphTT` runs one glyph program against
## per-glyph scratch copies (CVT/storage/twilight deep-copied so glyph
## runs never leak into each other or the session, mirroring skrifa
## `CowSlice` semantics). A faulting glyph program keeps its partial
## points in non-pedantic mode, like FreeType.
##
## Variations are unhandled: like the A2 default instance, sessions
## carry no `cvar` deltas and `GETVARIATION` falls back to IDEF
## lookup. `hmtx` advance adjustments (`hdmx`) are out of scope —
## layout owns advances and paint never moves them.
##
## Units: scales are 16.16, points 26.6 device pixels y-up, matching
## the `hintGlyph` autohinter convention so nvg can swap the source.

import std/tables
import std/options

import ./errors
import ./fixed
import ./tables
import ./graphics
import ./zone
import ./stack
import ./defs
import ./store
import ./program
import ./engine
import ./hintinstance
import ../autohint/types
import ../autohint/instance
import ../font
import ../draw
import ../sfnt
import ../glyf
import ../buffer

type
  TtStatus* = enum
    tsNone ## Font carries no TrueType bytecode; nvg should autohint.
    tsOff
      ## Bytecode present but disabled for this size by the `prep`
      ## program (INSTCTRL bit 0) or `gasp`; nvg should emit raw.
    tsOk ## Interpreter ran; contours hold hinted 26.6 y-up points.

  TtDropout* = enum
    tdIgnore
    tdSimpleWithStubs
    tdSimple
    tdSmartWithStubs
    tdSmart

  TtHintResult* = object
    status*: TtStatus
    contours*: seq[HintedContour]
    dropout*: TtDropout
    isComposite*: bool

  TtSession* = ref object ## Post-`prep` interpreter state for one (font, ppem, target).
    valid*: bool
    font*: ShaperFont
    varCoords*: seq[float32]
      ## Normalized variation coordinates for outline deltas
      ## (gvar tuning mirrors shaping; CVT deltas stay default).
    ppem*: int32
    xScale*: int32
    target*: Target
    funcs*: DefMap
    instrs*: DefMap
    cvt*: TtCvt
    storage*: TtStorage
    twilight*: TtZone
    retained*: TtRetained
    stackCap*: int
    tables*: BytecodeTables

const
  maxCachedBytecodeFonts = 16
  maxCachedSessions = 8

# Cache interpreter state per thread. Bound both caches so a long-lived
# renderer cannot retain every font and size it has drawn.
var tablesCache {.threadvar.}: OrderedTable[int, BytecodeTables]
var sessionCache {.threadvar.}: OrderedTable[string, TtSession]

proc clearThreadTtCaches*() =
  ## Releases the calling thread's bytecode tables and prepared sessions.
  reset(sessionCache)
  reset(tablesCache)

proc cacheInsert[K, V](cache: var OrderedTable[K, V], key: K, value: V, capacity: int) =
  if cache.len == capacity and not cache.hasKey(key):
    var oldest: K
    for cachedKey in cache.keys:
      oldest = cachedKey
      break
    cache.del(oldest)
  cache[key] = value

proc cachedTables*(f: ShaperFont): tuple[ok: bool, t: BytecodeTables] =
  ## Caches the parsed bytecode tables by shaper. It copies `fpgm`, `prep`
  ## and CVT data so the interpreter never aliases mutable program state.
  let key = f.ttTag
  if tablesCache.hasKey(key):
    let t = tablesCache[key]
    return (t.present, t)
  let (ok, t) = loadBytecodeTables(f)
  if ok:
    tablesCache.cacheInsert(key, t, maxCachedBytecodeFonts)
    return (t.present, t)
  (false, BytecodeTables())

proc targetTag(t: Target): string =
  if t.isMono:
    "m"
  else:
    "s" & $ord(t.mode) & (if t.symmetricRendering: "y" else: "n") &
      (if t.preserveLinearMetrics: "y" else: "n")

proc dropoutFromScan*(scanControl: bool, scanType: int32): TtDropout =
  ## Maps retained scan state to dropout control (ports skrifa
  ## `dropout::from_scan_state`, itself FreeType `ttgload.c`).
  if not scanControl:
    return tdIgnore
  case scanType
  of 0: tdSimpleWithStubs
  of 1: tdSimple
  of 4: tdSmartWithStubs
  of 5: tdSmart
  else: tdIgnore

proc glyphProgram*(f: SfntFont, gid: uint32): tuple[composite: bool, code: seq[uint8]] =
  ## Raw hinting bytecode for one glyph plus whether it is a composite
  ## (use `parseComposite` for composite instructions). Bounds-checked;
  ## malformed records yield empty code.
  let (ok, s, len) = f.glyphDataRange(gid)
  if not ok or len < 10:
    return (false, @[])
  let e = s + len
  if s < 0 or e > f.bytes.len:
    return (false, @[])
  let nc = int(readI16(f.bytes, s))
  if nc < 0:
    return (true, @[])
  if nc == 0:
    return (false, @[])
  let ilOff = s + 10 + 2 * nc
  if ilOff + 2 > e:
    return (false, @[])
  let ilen = int(readU16(f.bytes, ilOff))
  if ilen == 0:
    return (false, @[])
  let cOff = ilOff + 2
  if cOff < 0 or cOff + ilen > e:
    return (false, @[])
  (false, f.bytes[cOff ..< cOff + ilen])

proc toGlyphOutline*(cs: seq[TTContour]): GlyphOutline =
  ## 1:1 conversion preserving file point numbering (no DrawOp
  ## round-trip: that would materialize implicit midpoints and shift
  ## every bytecode point index past the first curve).
  result = GlyphOutline()
  for c in cs:
    var oc = OutlineContour(points: @[], closed: true)
    for p in c:
      oc.points.add(OutlinePoint(x: p.x, y: p.y, onCurve: p.onCurve))
    result.contours.add(oc)

type TtComp* = object ## One composite component (parsed record, font units).
  gid*: uint32
  a*, b*, c*, d*: int32 ## 2.16 transform (f2dot14 bits * 4), identity default.
  e*, f*: int32 ## Offset in font units, or matched point indices.
  matched*: bool
  useMyMetrics*: bool
  roundXy*: bool
  scaledOff*: bool
  hasXform*: bool

proc parseComposite*(
    f: SfntFont, gid: uint32
): tuple[ok: bool, comps: seq[TtComp], code: seq[uint8]] =
  ## Parses a composite record: components plus the trailing
  ## WE_HAVE_INSTRUCTIONS program (empty when absent). Bounds-checked;
  ## malformed records report `ok = false`.
  let (ok, s, len) = f.glyphDataRange(gid)
  if not ok or len < 10:
    return (false, @[], @[])
  let e = s + len
  if s < 0 or e > f.bytes.len or readI16(f.bytes, s) >= 0:
    return (false, @[], @[])
  var pos = s + 10
  var comps: seq[TtComp] = @[]
  var lastFlags = 0
  while true:
    if pos + 4 > e or comps.len > GlyfMaxDepth:
      return (false, @[], @[])
    let flags = int(readU16(f.bytes, pos))
    pos += 2
    lastFlags = flags
    let cg = readU16(f.bytes, pos)
    pos += 2
    var c = TtComp(gid: uint32(cg), a: 0x40000i32, b: 0i32, c: 0i32, d: 0x40000i32)
    if (flags and 1) != 0:
      if pos + 4 > e:
        return (false, @[], @[])
      c.e = readI16(f.bytes, pos)
      c.f = readI16(f.bytes, pos + 2)
      pos += 4
    else:
      if pos + 2 > e:
        return (false, @[], @[])
      # Single-byte args wrap (values >= 0x80 are negative offsets,
      # never a range fault like int8() would raise).
      c.e = int32(cast[int8](f.bytes[pos]))
      c.f = int32(cast[int8](f.bytes[pos + 1]))
      pos += 2
    if (flags and 8) != 0:
      if pos + 2 > e:
        return (false, @[], @[])
      let v = int32(readI16(f.bytes, pos))
      pos += 2
      c.a = v * 4
      c.d = v * 4
      c.hasXform = true
    elif (flags and 0x40) != 0:
      if pos + 4 > e:
        return (false, @[], @[])
      c.a = int32(readI16(f.bytes, pos)) * 4
      c.d = int32(readI16(f.bytes, pos + 2)) * 4
      pos += 4
      c.hasXform = true
    elif (flags and 0x80) != 0:
      if pos + 8 > e:
        return (false, @[], @[])
      c.a = int32(readI16(f.bytes, pos)) * 4
      c.b = int32(readI16(f.bytes, pos + 2)) * 4
      c.c = int32(readI16(f.bytes, pos + 4)) * 4
      c.d = int32(readI16(f.bytes, pos + 6)) * 4
      pos += 8
      c.hasXform = true
    c.matched = (flags and 2) == 0
    c.useMyMetrics = (flags and 0x200) != 0
    c.roundXy = (flags and 4) != 0
    c.scaledOff = (flags and 0x800) != 0 and c.hasXform
    comps.add(c)
    if (flags and 0x20) == 0:
      break
  var code: seq[uint8] = @[]
  # Trailing WE_HAVE_INSTRUCTIONS program (0x100 on last component).
  if (lastFlags and 0x100) != 0:
    if pos + 2 > e:
      return (false, @[], @[])
    let ilen = int(readU16(f.bytes, pos))
    pos += 2
    if ilen < 0 or pos + ilen > e:
      return (false, @[], @[])
    code = f.bytes[pos ..< pos + ilen]
  (true, comps, code)

proc outlineYMax(o: GlyphOutline): int32 =
  result = 0
  var first = true
  for c in o.contours:
    for p in c.points:
      if first:
        result = p.y
        first = false
      else:
        result = max(result, p.y)

proc dupInts(s: seq[int32]): seq[int32] =
  ## Independent copy (plain assignment would alias the backing
  ## array, leaking glyph-run writes into the session).
  result = newSeq[int32](s.len)
  for i in 0 ..< s.len:
    result[i] = s[i]

proc dupZone(z: TtZone): TtZone =
  result =
    TtZone(pts: newSeq[zone.TtPoint](z.pts.len), contours: newSeq[int](z.contours.len))
  for i in 0 ..< z.pts.len:
    result.pts[i] = z.pts[i]
  for i in 0 ..< z.contours.len:
    result.contours[i] = z.contours[i]

proc runGlyphProg*(
    sess: TtSession, code: seq[uint8], zone: TtZone, isComposite: bool
): tuple[zone: TtZone, dropout: TtDropout] =
  ## Runs one glyph program against per-glyph scratch state (fresh
  ## stack, deep-copied CVT/storage/twilight so runs never leak into
  ## the session or each other, mirroring skrifa `CowSlice`
  ## semantics). Faults keep partial points (FreeType behavior).
  var e = TtEngine(
    prog: newProgramState(sess.tables.fpgm, sess.tables.prep, code, tpGlyph),
    gfx: defaultGraphics(sess.xScale, sess.ppem, sess.target),
    funcs: sess.funcs,
    instrs: sess.instrs,
    cvt: TtCvt(vals: dupInts(sess.cvt.vals)),
    stor: TtStorage(vals: dupInts(sess.storage.vals)),
    stack: newValueStack(sess.stackCap, false),
  )
  e.gfx.retained = sess.retained
  e.gfx.isComposite = isComposite
  e.zones[0] = dupZone(sess.twilight)
  e.zones[1] = zone
  try:
    e.runProgram(tpGlyph, false)
  except TtError:
    discard
  (e.zones[1], dropoutFromScan(e.gfx.retained.scanControl, e.gfx.retained.scanType))

proc extractContours*(gz: TtZone): seq[HintedContour] =
  ## Repacks a hinted zone (phantoms excluded) into outlines.
  let n = gz.pts.len - phantomCount
  result = newSeq[HintedContour](gz.contours.len)
  for ci in 0 ..< gz.contours.len:
    let s =
      if ci == 0:
        0
      else:
        gz.contours[ci - 1] + 1
    let stop = gz.contours[ci]
    var pts = newSeq[tuple[x, y: int32, onCurve: bool]](max(0, stop - s + 1))
    var k = 0
    for ix in s .. stop:
      if ix >= 0 and ix < n:
        pts[k] = (gz.pts[ix].x, gz.pts[ix].y, gz.pts[ix].onCurve)
        inc k
    pts.setLen(k)
    result[ci] = HintedContour(pts: pts)

proc hintSimple*(
    sess: TtSession, gid: uint32, code: seq[uint8]
): tuple[ok: bool, contours: seq[HintedContour], dropout: TtDropout] =
  ## Hints a simple glyph: scaled zone, program, repack.
  let rc = sess.font.font.rawGlyphContours(gid, sess.varCoords)
  if rc.isNone:
    return (true, @[], tdIgnore)
  let g = toGlyphOutline(rc.get)
  if g.contours.len == 0:
    return (true, @[], tdIgnore)
  let yMax = outlineYMax(g)
  let (tyAsc, tyDesc) = sess.font.font.os2TypoMetrics()
  let z = buildZone(
    g,
    sess.xScale,
    sess.xScale,
    sess.font.font.hSideBearing(gid),
    sess.font.font.hAdvance(gid),
    tyAsc - yMax,
    tyAsc - tyDesc,
  )
  let (gz, dropout) = runGlyphProg(sess, code, z, false)
  (true, extractContours(gz), dropout)

proc hypot16(a, b, c, d: int32): tuple[x, y: int32] =
  ## FreeType's scaled-offset magnitude guess (see skrifa
  ## `load_composite`): component-wise hypot in 2.16.
  proc h(u, v: int32): int32 =
    let au = abs(u)
    let av = abs(v)
    if au > av:
      au + ((3 * av) shr 3)
    else:
      av + ((3 * au) shr 3)

  # Inputs are 2.16 matrix entries; work in 64 bit to be safe.
  let hx = h(a, b)
  let hy = h(c, d)
  (hx, hy)

proc hintComposite*(
  sess: TtSession, gid: uint32, comps: seq[TtComp], code: seq[uint8], depth: int = 0
): TtHintResult

proc hintComponent(
    sess: TtSession, gid: uint32, depth: int
): seq[tuple[x, y: int32, onCurve: bool]] =
  ## Hints one component glyph into device-space points, recursing
  ## through nested composites. Returns flattened points.
  result = @[]
  let (comp, code) = glyphProgram(sess.font.font, gid)
  if comp:
    if depth + 1 > GlyfMaxDepth:
      return
    let (ok, comps, ccode) = parseComposite(sess.font.font, gid)
    if not ok:
      return
    let hr = sess.hintComposite(gid, comps, ccode, depth + 1)
    for c in hr.contours:
      for p in c.pts:
        result.add(p)
    return
  let (ok, contours, _) = sess.hintSimple(gid, code)
  if not ok:
    return
  for c in contours:
    for p in c.pts:
      result.add(p)

proc hintComposite*(
    sess: TtSession, gid: uint32, comps: seq[TtComp], code: seq[uint8], depth = 0
): TtHintResult =
  ## Hints a composite by hinting each component separately (fresh
  ## scratch state per component, as FreeType's scaler loads hinted
  ## components) then assembling with transforms and offsets.
  ## Differs from skrifa here by design: skrifa only runs the
  ## composite's own program, leaving programmed diacritics unhinted.
  if depth > GlyfMaxDepth:
    return TtHintResult(status: tsOk)
  var accPts: seq[tuple[x, y: int32, onCurve: bool]] = @[]
  var accContours: seq[int] = @[]
  for c in comps:
    let rc = sess.font.font.rawGlyphContours(c.gid, sess.varCoords)
    if rc.isNone:
      continue
    var hasPts = false
    var rawLens: seq[int] = @[]
    for cc in rc.get:
      rawLens.add(cc.len)
      if cc.len > 0:
        hasPts = true
    if not hasPts:
      continue
    var subPts: seq[tuple[x, y: int32, onCurve: bool]] = @[]
    if c.gid == gid:
      # Self-reference guard (malformed fonts): unhinted, scaled.
      for cc in rc.get:
        for p in cc:
          subPts.add(
            (fixedMul(p.x, sess.xScale), fixedMul(p.y, sess.xScale), p.onCurve)
          )
    else:
      let flat = sess.hintComponent(c.gid, depth + 1)
      var k = 0
      for L in rawLens:
        for i in 0 ..< L:
          if k < flat.len:
            subPts.add(flat[k])
            inc k
      if subPts.len == 0:
        continue
    # Transform in device space (2.16 matrix via 16.16 multiply,
    # mirroring skrifa's Fixed math on scaled points).
    if c.hasXform:
      for i in 0 ..< subPts.len:
        let (x, y) = (subPts[i].x, subPts[i].y)
        subPts[i].x = wadd(fixedMul(x, c.a), fixedMul(y, c.b))
        subPts[i].y = wadd(fixedMul(x, c.c), fixedMul(y, c.d))
    # Anchor offset.
    var ox, oy = 0i32
    if c.matched:
      var bi = -1
      var ci2 = -1
      if c.e >= 0 and int(c.e) < accPts.len:
        bi = int(c.e)
      if c.f >= 0 and int(c.f) < subPts.len:
        ci2 = int(c.f)
      if bi < 0 or ci2 < 0:
        continue
      ox = wsub(accPts[bi].x, subPts[ci2].x)
      oy = wsub(accPts[bi].y, subPts[ci2].y)
    else:
      ox = fixedMul(c.e, sess.xScale)
      oy = fixedMul(c.f, sess.xScale)
      if c.scaledOff:
        let h = hypot16(c.a, c.b, c.c, c.d)
        ox = fixedMul(ox, h.x)
        oy = fixedMul(oy, h.y)
      if c.roundXy:
        oy = ttRound(oy)
        if sess.target.isFull():
          ox = ttRound(ox)
    for i in 0 ..< subPts.len:
      subPts[i].x = wadd(subPts[i].x, ox)
      subPts[i].y = wadd(subPts[i].y, oy)
    let base = accPts.len
    var k = 0
    for L in rawLens:
      if L == 0 or k >= subPts.len:
        continue
      let take = min(L, subPts.len - k)
      for i in 0 ..< take:
        accPts.add(subPts[k])
        inc k
      accContours.add(accPts.len - 1)
  if accPts.len == 0:
    return TtHintResult(status: tsOk)
  # Assemble the glyph zone: unscaled = scaled-bits copy (skrifa
  # convention for composites), original = current.
  var z = TtZone()
  for p in accPts:
    z.pts.add(
      zone.TtPoint(
        ux: p.x, uy: p.y, x: p.x, y: p.y, ox: p.x, oy: p.y, onCurve: p.onCurve
      )
    )
  for e2 in accContours:
    z.contours.add(e2)
  # Phantoms from assembled bounds + glyph metrics (rounded to whole
  # pixels like skrifa's scaler).
  var xMin = 0i32
  var yMax = 0i32
  var first = true
  let rcAll = sess.font.font.rawGlyphContours(gid, sess.varCoords)
  if rcAll.isSome:
    for cc in rcAll.get:
      for p in cc:
        if first:
          xMin = p.x
          yMax = p.y
          first = false
        else:
          xMin = min(xMin, p.x)
          yMax = max(yMax, p.y)
  let (tyAsc, tyDesc) = sess.font.font.os2TypoMetrics()
  let lsb = sess.font.font.hSideBearing(gid)
  let adv = sess.font.font.hAdvance(gid)
  let phUX = [xMin - lsb, xMin - lsb + adv, 0i32, 0i32]
  let phUY = [0i32, 0i32, tyAsc, tyDesc]
  for i in 0 ..< phantomCount:
    let x = fixedMul(phUX[i], sess.xScale)
    let y = fixedMul(phUY[i], sess.xScale)
    z.pts.add(
      zone.TtPoint(
        ux: ttRound(x),
        uy: ttRound(y),
        x: ttRound(x),
        y: ttRound(y),
        ox: x,
        oy: y,
        onCurve: false,
      )
    )
  let (gz, dropout) = runGlyphProg(sess, code, z, true)
  TtHintResult(
    status: tsOk, contours: extractContours(gz), dropout: dropout, isComposite: true
  )

proc reconfigure*(
    f: ShaperFont, t: BytecodeTables, ppem, xScale: int32, target: Target
): TtSession =
  ## Builds a session: sized buffers, `fpgm`, then `prep` (mutations
  ## persist into the session, mirroring skrifa `reconfigure`). A
  ## faulting program yields an invalid session; callers fall back.
  result = TtSession(
    valid: false,
    font: f,
    varCoords: f.varCoords,
    ppem: ppem,
    xScale: xScale,
    target: target,
    tables: t,
  )
  let inst = setupInstance(t, xScale, ppem, target)
  var e = newEngine(inst, t.fpgm, t.prep, @[], 0, @[])
  try:
    e.runProgram(tpFont, false)
    e.runProgram(tpControl, false)
  except TtError:
    return
  result.funcs = e.funcs
  result.instrs = e.instrs
  result.cvt = e.cvt
  result.storage = e.stor
  result.twilight = e.zones[0]
  result.retained = e.gfx.retained
  result.stackCap = e.stack.buf.len
  result.tables = t
  result.valid = true

proc getSession*(
    f: ShaperFont, t: BytecodeTables, ppem: float64, target: Target
): TtSession =
  ## Cached session for one font, variation location, device size and target.
  let ppemI = max(1i32, int32(ppem + 0.5))
  let sc = newScale(float32(ppem), int32(f.unitsPerEm), false, target)
  let key = $f.ttTag & "|" & $ppemI & "|" & $sc.xScale & "|" & targetTag(target)
  result = sessionCache.getOrDefault(key)
  if result != nil and result.varCoords == f.varCoords:
    return
  result = reconfigure(f, t, ppemI, sc.xScale, target)
  sessionCache.cacheInsert(key, result, maxCachedSessions)

proc hintGlyphTT*(f: ShaperFont, gid: uint32, ppem: float64, t: Target): TtHintResult =
  ## Hints one glyph with the TrueType interpreter. `tsNone` means the
  ## font has no bytecode (nvg should autohint); `tsOff` means the
  ## font disabled hinting for this size (nvg should emit raw);
  ## `tsOk` carries hinted 26.6 y-up contours at the glyph origin.
  let (tok, tabs) = cachedTables(f)
  if not tok or not preferInterpreter(tabs):
    return TtHintResult(status: tsNone)
  let sess = getSession(f, tabs, ppem, t)
  if not sess.valid:
    return TtHintResult(status: tsNone)
  if (sess.retained.instructControl and 1) != 0:
    return TtHintResult(status: tsOff)
  if (gaspBehavior(sess.tables, int(sess.ppem)) and gaspGridfit) == 0:
    return TtHintResult(status: tsOff)
  let (composite, code) = glyphProgram(f.font, gid)
  if composite:
    if f.font.rawGlyphContours(gid, sess.varCoords).isNone:
      return TtHintResult(status: tsOk)
    let (ok, comps, ccode) = parseComposite(f.font, gid)
    if not ok:
      # Malformed composite record: fall back to the autohinter,
      # which flattens what it can.
      return TtHintResult(status: tsNone)
    if comps.len == 0:
      return TtHintResult(status: tsOk)
    return sess.hintComposite(gid, comps, ccode)
  let (ok, contours, dropout) = sess.hintSimple(gid, code)
  if not ok:
    return TtHintResult(status: tsOk)
  TtHintResult(status: tsOk, contours: contours, dropout: dropout, isComposite: false)
