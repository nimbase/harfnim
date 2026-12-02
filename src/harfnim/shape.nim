when defined(nimony):
  import ./compat

## Full shaping orchestration: ShapePlan + shape() entry.
##
## Mirrors harfrust shape.rs / ot/layout.rs. Arabic joining, fallback
## presentation forms (unicode and win1256), Hebrew composition and mark
## reorder, Hangul jamo composition, Thai SARA AM split and PUA fallback,
## Indic consonant-syllable reordering, Khmer Coeng/Ro pref reordering,
## Myanmar reph positioning, USE repha/pref recording and post-base
## reordering, mark/cursive GPOS, fallback mark positioning, and stch
## stretching are implemented.

import std/options

import ./aat/morx
import ./buffer
import ./direction
import ./feature
import ./font
import ./normalize
import ./script
import ./tag
import ./unicode
import ./varstore
import ./ot/arabic
import ./ot/coverage
import ./ot/gpos
import ./ot/gsub
import ./ot/hangul
import ./ot/hebrew
import ./ot/indic
import ./ot/khmer
import ./ot/map
import ./ot/maskbits
import ./ot/myanmar
import ./ot/shaper
import ./ot/thai
import ./ot/use

export buffer
export feature
export font
export tag

type
  ShapePlan* = object
    ## Reusable shaping plan.
    scriptTag*: Tag
    ## OpenType script tag.
    langTag*: Tag
    ## OpenType language tag.
    features*: seq[Feature]
    ## Requested features.

proc newShapePlan*(scriptTag, langTag: Tag,
    features: openArray[Feature]): ShapePlan =
  ## Builds a shaping plan, copying the feature list.
  var feats = newSeq[Feature](features.len)
  for i in 0 ..< features.len:
    feats[i] = features[i]
  ShapePlan(scriptTag: scriptTag, langTag: langTag, features: feats)

proc scriptTagForBuffer(b: Buffer): Tag =
  # Derives the script tag, defaulting when the script is unknown.
  if b.script.isSome:
    # TODO: full ISO 15924 to OpenType script-tag mapping (harfrust
    # hb_ot_tag_from_script has special cases); lowercasing covers
    # Latin, Arabic, and most scripts in our synthetic fonts.
    b.script.get.tag().toLower()
  else:
    defaultScriptTag()

proc langTagForBuffer(b: Buffer): Tag =
  # TODO: BCP47 to OpenType language-tag mapping (harfrust map language).
  # For now always the default language system.
  discard b
  defaultLanguageTag()

proc shaperForBuffer(buf: Buffer, gsubOpt: Option[GsubData],
    scriptTag: Tag): ShaperKind =
  ## Shaper routing for the buffer, mirroring harfrust `categorize`.
  ## Indic-family scripts consult the GSUB script they resolve to so
  ## DFLT/latn-designed fonts stay on the default path.
  var gs: Option[Tag] = none(Tag)
  if gsubOpt.isSome:
    gs = gsubScriptTagFor(gsubOpt.get, scriptTag)
  categorizeShaper(buf.script, buf.direction.isHorizontal(), gs)

proc formClusters(b: var Buffer) =
  ## Merges grapheme clusters (base plus continuation marks) so marks
  ## share their base cluster, mirroring harfrust form_clusters.
  if (b.scratchFlags and ScratchFlagHasContinuations) == 0u32:
    return
  var i = 0
  while i < b.len:
    var j = i + 1
    while j < b.len and j < b.info.len and b.info[j].isContinuation():
      inc j
    if j - i > 1 and i < b.info.len:
      b.mergeGraphemeClusters(i, min(j, b.info.len))
    i = j

proc insertDottedCircle(b: var Buffer) =
  # Inserts a dotted circle before a leading mark.
  if b.isEmpty():
    return
  if b.flags.contains(DoNotInsertDottedCircle):
    return
  if b.len > b.info.len:
    return
  if not b.info[0].isUnicodeMark():
    return
  if not b.ensure(b.len + 1):
    return
  let cluster =
    if b.len > 0: b.info[0].cluster
    else: 0u32
  for i in countdown(b.len - 1, 0):
    b.info[i + 1] = b.info[i]
  b.info[0] = GlyphInfo(glyphId: 0x25CCu32, cluster: cluster)
  inc b.len
  var scratch = 0u32
  b.info[0].initUnicodeProps(scratch)

proc setBaseAdvances(b: var Buffer, sf: ShaperFont) =
  # Sets base advances from scaled font metrics.
  if b.direction.isHorizontal():
    for i in 0 ..< b.len:
      if i < b.info.len and i < b.pos.len:
        b.pos[i].xAdvance = sf.hAdvance(newGlyphId(b.info[i].glyphId))
  else:
    # TODO: vertical origin adjustment (needs vOrigin from extents/metrics).
    for i in 0 ..< b.len:
      if i < b.info.len and i < b.pos.len:
        b.pos[i].yAdvance = sf.vAdvance(newGlyphId(b.info[i].glyphId))

proc setFallbackSpaceAdvances(buf: var Buffer, sf: ShaperFont) =
  # Normalization records which space separators use a substitute glyph.
  let horizontal = buf.direction.isHorizontal()
  let upem = int32(sf.unitsPerEm)
  let em = int64(if horizontal: sf.scale.scaleX(upem) else: sf.scale.scaleY(upem))
  let sign = if horizontal: 1'i64 else: -1'i64
  let invisible = buf.invisibleGlyph()
  for i in 0 ..< buf.len:
    let kind = buf.info[i].unicodeSpaceFallbackType()
    if kind != SpaceNotSpace and not buf.info[i].ligated():
      var advance = int64(if horizontal: buf.pos[i].xAdvance else: buf.pos[i].yAdvance)
      if invisible.isSome and invisible.get.value != 0 and
          buf.info[i].glyphId == invisible.get.value:
        advance = sign * (em div 4)
      case kind
      of SpaceEm, SpaceEm2, SpaceEm3, SpaceEm4, SpaceEm5, SpaceEm6, SpaceEm16:
        let divisor = int64(kind)
        advance = sign * ((em + divisor div 2) div divisor)
      of Space4Em18:
        advance = sign * ((em * 4) div 18)
      of SpaceFigure, SpacePunctuation:
        let candidates = if kind == SpaceFigure: "0123456789" else: ".,"
        for ch in candidates:
          let glyph = sf.nominalGlyph(uint32(ch))
          if glyph.isSome:
            advance = int64(if horizontal: sf.hAdvance(glyph.get) else: sf.vAdvance(glyph.get))
            break
      of SpaceNarrow:
        advance = advance div 2
      else:
        discard
      let position = int32(clamp(advance, int64(low(int32)), int64(high(int32))))
      if horizontal:
        buf.pos[i].xAdvance = position
      else:
        buf.pos[i].yAdvance = position

proc synthesizeGlyphClasses*(buf: var Buffer) =
  ## Fallback GDEF: bases vs marks from Unicode categories, mirroring
  ## harfrust synthesize_glyph_classes (used when the font has no GDEF).
  for i in 0 ..< min(buf.len, buf.info.len):
    var g = addr buf.info[i]
    let isMark = g[].generalCategory() == GcNonSpacingMark and
      not g[].isInfoDefaultIgnorable()
    let cls = if isMark: GlyphPropMark else: GlyphPropBaseGlyph
    g[].setGlyphProps((g[].glyphProps() and not GlyphPropClassMask) or cls)

export maskbits

type
  ArabicMasks* = object
    ## Precomputed Arabic feature masks.
    actions*: array[8, uint32]
    ## Joining action masks.
    stchMask*, stchVal*: uint32
    ## stch mask and value.
    ccmpMask*, ccmpVal*: uint32
    ## ccmp mask and value.
    loclMask*, loclVal*: uint32
    ## locl mask and value.
    rligMask*, rligVal*: uint32
    ## rlig mask and value.
    caltMask*, caltVal*: uint32
    ## calt mask and value.
    ligaMask*, ligaVal*: uint32
    ## liga mask and value.
    cligMask*, cligVal*: uint32
    ## clig mask and value.
    msetMask*, msetVal*: uint32
    ## mset mask and value.
    nextBit*: uint32
    ## Next free mask bit.

proc prepareArabicMasks*(buf: var Buffer): ArabicMasks =
  ## Allocates arabic masks and runs joining on codepoints. Call before
  ## mapGlyphsFast (joining needs Unicode codepoints, not glyph IDs).
  result = ArabicMasks()
  var nextBit = 8u32
  for i in 0 ..< 7:
    let (m, _) = allocMaskBit(nextBit, 1u32)
    result.actions[i] = m
  result.actions[7] = 0u32
  (result.stchMask, result.stchVal) = allocMaskBit(nextBit, 1u32)
  (result.ccmpMask, result.ccmpVal) = allocMaskBit(nextBit, 1u32)
  (result.loclMask, result.loclVal) = allocMaskBit(nextBit, 1u32)
  (result.rligMask, result.rligVal) = allocMaskBit(nextBit, 1u32)
  (result.caltMask, result.caltVal) = allocMaskBit(nextBit, 1u32)
  (result.ligaMask, result.ligaVal) = allocMaskBit(nextBit, 1u32)
  (result.cligMask, result.cligVal) = allocMaskBit(nextBit, 1u32)
  (result.msetMask, result.msetVal) = allocMaskBit(nextBit, 1u32)
  result.nextBit = nextBit
  let isMong = buf.script.isSome and buf.script.get == Mongolian
  buf.setupMasksArabic(result.actions, isMong)
  for (m, v) in [(result.stchMask, result.stchVal),
      (result.ccmpMask, result.ccmpVal), (result.loclMask, result.loclVal),
      (result.rligMask, result.rligVal), (result.caltMask, result.caltVal),
      (result.ligaMask, result.ligaVal), (result.cligMask, result.cligVal),
      (result.msetMask, result.msetVal)]:
    if m != 0u32:
      buf.setMasks(v, m, GlobalStart, GlobalEnd)

proc applyArabicGsub*(buf: var Buffer, gsub: GsubData, scriptTag,
    langTag: Tag, userFeatures: openArray[Feature], sf: ShaperFont,
    am: ArabicMasks) =
  ## Ordered Arabic GSUB with precomputed masks (call after mapping).
  let maskArray = am.actions
  let stchMask = am.stchMask
  let ccmpMask = am.ccmpMask
  let loclMask = am.loclMask
  let rligMask = am.rligMask
  let caltMask = am.caltMask
  let ligaMask = am.ligaMask
  let cligMask = am.cligMask
  let msetMask = am.msetMask
  let langOpt = gsubLangSys(gsub, scriptTag, langTag)
  template lookupsFor(tagStr: string): seq[uint16] =
    if langOpt.isNone: newSeq[uint16]()
    else: gsubLookupsForLang(gsub, langOpt.get,
      tagFromStr(tagStr).toU32())
  # Order mirrors harfrust arabic collect_features (pauses between each).
  template applyMasked(tagStr: string, mask: uint32) =
    if mask != 0u32:
      let lks = lookupsFor(tagStr)
      if lks.len > 0:
        buf.applySubstLookups(gsub, lks, mask)
  applyMasked("stch", stchMask)
  # Record stch multiplications for the justification pass, mirroring
  # harfrust record_stch (a GSUB pause right after stch).
  buf.recordStch(stchMask != 0u32 and lookupsFor("stch").len > 0)
  applyMasked("ccmp", ccmpMask)
  applyMasked("locl", loclMask)
  const arabTags = ["isol", "fina", "fin2", "fin3", "medi", "med2", "init"]
  for i, t in arabTags:
    applyMasked(t, maskArray[i])
  # rlig with unicode fallback afterwards.
  applyMasked("rlig", rligMask)
  let isArab = buf.script.isSome and buf.script.get == Arabic
  if isArab:
    var needsFallback = true
    for t in arabTags:
      if lookupsFor(t).len > 0:
        needsFallback = false
        break
    if needsFallback and rligMask != 0u32:
      let nominal = proc(cp: uint32): Option[GlyphId] {.closure.} = sf.nominalGlyph(cp)
      let s0 = buildFallbackSingles(nominal, 0)
      let s1 = buildFallbackSingles(nominal, 1)
      let s2 = buildFallbackSingles(nominal, 2)
      let s3 = buildFallbackSingles(nominal, 3)
      let lig3pre = buildFallbackLigs(nominal, true, false)
      let lig2pre = buildFallbackLigs(nominal, false, false)
      let ligMpre = buildFallbackLigs(nominal, false, true)
      let unicodeEmpty = s0.len == 0 and s1.len == 0 and s2.len == 0 and
        s3.len == 0 and lig3pre.len == 0 and lig2pre.len == 0 and
        ligMpre.len == 0
      if unicodeEmpty and isWin1256Font(nominal):
        # Legacy Windows-1256 fonts with GSUB but no arab joining
        # lookups: direct gid mappings, with the lam-alef ligature
        # first (it must match before the singles replace its
        # components).
        buf.applyFallbackLig(win1256LamAlefLigs(), rligMask, true)
        for fi in 0 ..< 3:
          var featTagW = ""
          case fi
          of 0: featTagW = "init"
          of 1: featTagW = "medi"
          else: featTagW = "fina"
          var mW = 0u32
          for ai, at in arabTags:
            if at == featTagW:
              mW = maskArray[ai]
              break
          if mW != 0u32:
            buf.applyFallbackSingle(win1256Singles(fi), mW)
        buf.applyFallbackLig(win1256ShaddaLigs(), rligMask, false)
      else:
        let all = [(s0, 0), (s1, 1), (s2, 2), (s3, 3)]
        # Map init/medi/fina/isol fallback to the arabic action masks.
        # FALLBACK_FEATURES order is init, medi, fina, isol.
        let actionForFeat = [ArabicInit, ArabicMedi, ArabicFina, ArabicIsol]
        for k in 0 ..< 4:
          let (mappings, fi) = all[k]
          # Find which arabic tag this fallback corresponds to.
          var featTag = ""
          case fi
          of 0: featTag = "init"
          of 1: featTag = "medi"
          of 2: featTag = "fina"
          else: featTag = "isol"
          # Determine mask: use the arabic action mask if the font lacks the
          # feature, else the rlig mask is irrelevant here. We apply the
          # fallback substitutions under the arabic action mask so only
          # correctly joined glyphs are replaced.
          var m = 0u32
          for ai, at in arabTags:
            if at == featTag:
              m = maskArray[ai]
              break
          discard actionForFeat
          if m != 0u32:
            buf.applyFallbackSingle(mappings, m)
        buf.applyFallbackLig(lig3pre, rligMask, true)
        buf.applyFallbackLig(lig2pre, rligMask, true)
        buf.applyFallbackLig(ligMpre, rligMask, false)
  applyMasked("calt", caltMask)
  applyMasked("liga", ligaMask)
  applyMasked("clig", cligMask)
  applyMasked("mset", msetMask)
  # User features last, with fresh low bits that do not disturb arabic bits
  # (they start above the arabic allocation). Features the arabic path
  # already applied with joining-aware masks are skipped to avoid applying
  # them twice (the global re-application would be redundant).
  const arabAutoGsub = ["stch", "ccmp", "locl", "isol", "fina", "fin2",
    "fin3", "medi", "med2", "init", "rlig", "calt", "liga", "clig", "mset"]
  var uBit = am.nextBit
  for f in userFeatures:
    if f.value == 0u32:
      continue
    var covered = false
    for t in arabAutoGsub:
      if f.tag.toU32() == tagFromStr(t).toU32():
        covered = true
        break
    if covered:
      continue
    let (m, v) = allocMaskBit(uBit, f.value)
    if m == 0u32:
      continue
    let lks =
      if langOpt.isNone: newSeq[uint16]()
      else: gsubLookupsForLang(gsub, langOpt.get, f.tag.toU32())
    if lks.len == 0:
      continue
    buf.setMasks(v, m, f.start, f.stop)
    buf.applySubstLookups(gsub, lks, m)

proc applyArabicFallback*(buf: var Buffer, sf: ShaperFont,
    am: ArabicMasks) =
  ## Fallback when the font has no GSUB: synthesize presentation forms.
  let nominal = proc(cp: uint32): Option[GlyphId] {.closure.} = sf.nominalGlyph(cp)
  const arabTags = ["isol", "fina", "fin2", "fin3", "medi", "med2", "init"]
  let allSingles = [buildFallbackSingles(nominal, 0),
    buildFallbackSingles(nominal, 1), buildFallbackSingles(nominal, 2),
    buildFallbackSingles(nominal, 3)]
  let allLig3 = buildFallbackLigs(nominal, true, false)
  let allLig2 = buildFallbackLigs(nominal, false, false)
  let allLigM = buildFallbackLigs(nominal, false, true)
  let unicodeEmpty = allSingles[0].len == 0 and allSingles[1].len == 0 and
    allSingles[2].len == 0 and allSingles[3].len == 0 and
    allLig3.len == 0 and allLig2.len == 0 and allLigM.len == 0
  if unicodeEmpty and isWin1256Font(nominal):
    # Legacy Windows-1256 fonts: direct gid mappings, with the
    # lam-alef ligature first (it must match before the singles
    # replace its components).
    buf.applyFallbackLig(win1256LamAlefLigs(), am.rligMask, true)
    for fi in 0 ..< 3:
      var featTag = ""
      case fi
      of 0: featTag = "init"
      of 1: featTag = "medi"
      else: featTag = "fina"
      var m = 0u32
      for ai, at in arabTags:
        if at == featTag:
          m = am.actions[ai]
          break
      if m != 0u32:
        buf.applyFallbackSingle(win1256Singles(fi), m)
    buf.applyFallbackLig(win1256ShaddaLigs(), am.rligMask, false)
    return
  for fi in 0 ..< 4:
    let mappings = allSingles[fi]
    var featTag = ""
    case fi
    of 0: featTag = "init"
    of 1: featTag = "medi"
    of 2: featTag = "fina"
    else: featTag = "isol"
    var m = 0u32
    for ai, at in arabTags:
      if at == featTag:
        m = am.actions[ai]
        break
    if m != 0u32:
      buf.applyFallbackSingle(mappings, m)
  buf.applyFallbackLig(allLig3, am.rligMask, true)
  buf.applyFallbackLig(allLig2, am.rligMask, true)
  buf.applyFallbackLig(allLigM, am.rligMask, false)

proc applyDefaultGpos*(buf: var Buffer, gpos: GposData, scriptTag,
    langTag: Tag, userFeatures: openArray[Feature], scale: Scale,
    store: VarStore = VarStore(), coords: seq[float32] = @[]) =
  ## Applies mark/mkmk/curs/dist/abvm/blwm by default plus user features.
  const autoTags = ["abvm", "blwm", "mark", "mkmk", "curs", "dist"]
  let langOpt = gposLangSys(gpos, scriptTag, langTag)
  if langOpt.isNone:
    return
  let lang = langOpt.get
  var nextBit = 8u32
  var autoMasks = default(array[6, tuple[mask, val: uint32]])
  for i in 0 ..< 6:
    autoMasks[i] = allocMaskBit(nextBit, 1u32)
  for i, t in autoTags:
    let (m, v) = autoMasks[i]
    if m == 0u32:
      continue
    let lks = gposLookupsForLang(gpos, lang, tagFromStr(t).toU32())
    if lks.len == 0:
      continue
    buf.setMasks(v, m, GlobalStart, GlobalEnd)
    buf.applyPosLookups(gpos, lks, m, scale, store, coords)
  # User-requested GPOS (kern etc) with shared allocation above arabic bits.
  # Features already applied above with automatic masks are skipped.
  var uBit = nextBit
  for f in userFeatures:
    if f.value == 0u32:
      continue
    var covered = false
    for t in autoTags:
      if f.tag.toU32() == tagFromStr(t).toU32():
        covered = true
        break
    if covered:
      continue
    let (m, v) = allocMaskBit(uBit, f.value)
    if m == 0u32:
      continue
    let lks = gposLookupsForLang(gpos, lang, f.tag.toU32())
    if lks.len == 0:
      continue
    buf.setMasks(v, m, f.start, f.stop)
    buf.applyPosLookups(gpos, lks, m, scale, store, coords)

proc zeroMarkWidths(buf: var Buffer, adjust: bool, classes: Option[ClassDef]) =
  const GdefMark = 3'u32
  let horiz = buf.direction.isHorizontal()
  for i in 0 ..< min(buf.len, min(buf.info.len, buf.pos.len)):
    let glyph = buf.info[i]
    let isMark = if classes.isSome: classes.get.classOf(glyph.glyphId) == GdefMark
      else: glyph.isMarkGlyph()
    if isMark:
      if adjust:
        if horiz:
          buf.pos[i].xOffset -= buf.pos[i].xAdvance
        else:
          buf.pos[i].yOffset -= buf.pos[i].yAdvance
      buf.pos[i].xAdvance = 0i32
      buf.pos[i].yAdvance = 0i32

proc zeroMarkWidths*(buf: var Buffer, adjust: bool) =
  ## Zeroes advances of marks classified in the buffer, optionally shifting offsets.
  buf.zeroMarkWidths(adjust, none(ClassDef))

proc recategorizeMarks*(buf: var Buffer) =
  ## Maps script-specific combining classes to fallback placement classes.
  const classes = modifiedCombiningClassTable
  for i in 0 ..< min(buf.len, buf.info.len):
    if buf.info[i].generalCategory() == GcNonSpacingMark:
      let placement = case buf.info[i].modifiedCombiningClass()
        of classes[29], classes[32]: CcBelow # Arabic kasratan and kasra.
        of classes[27], classes[28], classes[30], classes[31], classes[33],
            classes[34], classes[35], classes[36]: CcAbove
        else: continue
      buf.info[i].setModifiedCombiningClass(placement)

proc hideDefaultIgnorables(buf: var Buffer, sf: ShaperFont) =
  ## Mirrors harfrust hide_default_ignorables: default ignorables take
  ## the space glyph when the font has one (else they are deleted),
  ## unless preservation or removal was requested.
  if (buf.scratchFlags and ScratchFlagHasDefaultIgnorables) == 0u32:
    return
  if buf.flags.contains(PreserveDefaultIgnorables):
    return
  if buf.flags.contains(RemoveDefaultIgnorables):
    buf.deleteGlyphsInplace(isInfoDefaultIgnorable)
    return
  let space = sf.nominalGlyph(0x20u32)
  if space.isSome:
    for i in 0 ..< min(buf.len, buf.info.len):
      if buf.info[i].isInfoDefaultIgnorable():
        buf.info[i].glyphId = space.get.value
  else:
    buf.deleteGlyphsInplace(isInfoDefaultIgnorable)

proc zeroWidthDefaultIgnorables*(buf: var Buffer) =
  ## Mirrors harfrust zero_width_default_ignorables.
  if (buf.scratchFlags and ScratchFlagHasDefaultIgnorables) == 0u32:
    return
  if buf.flags.contains(PreserveDefaultIgnorables):
    return
  if buf.flags.contains(RemoveDefaultIgnorables):
    return
  let horiz = buf.direction.isHorizontal()
  for i in 0 ..< min(buf.len, buf.info.len):
    if i >= buf.pos.len:
      break
    if buf.info[i].isInfoDefaultIgnorable():
      buf.pos[i].xAdvance = 0i32
      buf.pos[i].yAdvance = 0i32
      if horiz:
        buf.pos[i].xOffset = 0i32
      else:
        buf.pos[i].yOffset = 0i32

func clampPosition(value: int64): int32 =
  int32(clamp(value, int64(low(int32)), int64(high(int32))))

func fallbackMarkX(mark: GlyphExtents, width: int64, placement: uint8,
    forward: bool): int64 =
  let bearing = int64(mark.xBearing)
  case placement
  of CcAttachedBelowLeft, CcBelowLeft, CcAboveLeft:
    -bearing
  of CcAttachedAboveRight, CcBelowRight, CcAboveRight:
    width - int64(mark.width) - bearing
  of CcDoubleBelow, CcDoubleAbove:
    let edge = if forward: width else: 0'i64
    edge - int64(mark.width) div 2 - bearing
  else:
    (width - int64(mark.width)) div 2 - bearing

proc fallbackMarkY(mark: GlyphExtents, top, bottom: var int64, gap: int64,
    placement: uint8): int64 =
  result = 0
  let markTop = int64(mark.yBearing)
  let markBottom = markTop + int64(mark.height)
  case placement
  of CcAttachedBelowLeft, CcAttachedBelow, CcBelowLeft, CcBelow, CcBelowRight,
      CcDoubleBelow:
    if placement notin {CcAttachedBelowLeft, CcAttachedBelow}:
      bottom -= gap
    result = bottom - markTop
    if (gap > 0) == (result > 0):
      result = 0
    bottom = markBottom + result
  of CcAttachedAbove, CcAttachedAboveRight, CcAboveLeft, CcAbove, CcAboveRight,
      CcDoubleAbove:
    if placement notin {CcAttachedAbove, CcAttachedAboveRight}:
      top += gap
    result = top - markBottom
    if (gap > 0) != (result > 0):
      result -= result div 2
    top = markTop + result
  else:
    discard

proc positionFallbackCluster(buf: var Buffer, sf: ShaperFont, base, stop: int,
    gap: int64, adjust: bool) =
  buf.unsafeToBreakRange(some(base), some(stop))
  let gid = newGlyphId(buf.info[base].glyphId)
  let bounds = sf.glyphExtents(gid)
  if bounds.isNone:
    for i in base + 1 ..< stop:
      if buf.info[i].generalCategory() == GcNonSpacingMark:
        if adjust:
          buf.pos[i].xOffset = clampPosition(
            int64(buf.pos[i].xOffset) - int64(buf.pos[i].xAdvance))
        buf.pos[i].xAdvance = 0
        buf.pos[i].yAdvance = 0
    return

  let width = int64(sf.hAdvance(gid))
  let forward = buf.direction.isForward()
  let baseTop = int64(bounds.get.yBearing) + int64(buf.pos[base].yOffset)
  let baseBottom = baseTop + int64(bounds.get.height)
  let penDirection = if forward: -1'i64 else: 1'i64
  var penX = if forward: -int64(buf.pos[base].xAdvance) else: 0'i64
  var penY = if forward: -int64(buf.pos[base].yAdvance) else: 0'i64
  var previousClass = CcInvalid
  var top = baseTop
  var bottom = baseBottom
  for i in base + 1 ..< stop:
    let placement = buf.info[i].modifiedCombiningClass()
    if placement == 0 or buf.info[i].isInfoDefaultIgnorable():
      penX += penDirection * int64(buf.pos[i].xAdvance)
      penY += penDirection * int64(buf.pos[i].yAdvance)
    else:
      if placement != previousClass:
        top = baseTop
        bottom = baseBottom
        previousClass = placement
      let mark = sf.glyphExtents(newGlyphId(buf.info[i].glyphId))
      if mark.isSome:
        buf.pos[i].xOffset = clampPosition(penX + fallbackMarkX(mark.get, width,
          placement, forward))
        buf.pos[i].yOffset = clampPosition(penY + fallbackMarkY(mark.get, top,
          bottom, gap, placement))
      else:
        buf.pos[i].xOffset = clampPosition(penX + int64(buf.pos[i].xOffset))
        buf.pos[i].yOffset = clampPosition(penY + int64(buf.pos[i].yOffset))
      buf.pos[i].xAdvance = 0
      buf.pos[i].yAdvance = 0

proc fallbackPositionMarks(buf: var Buffer, sf: ShaperFont, adjust: bool) =
  if not buf.direction.isHorizontal():
    return
  let gap = int64(sf.scale.scaleY(int32(sf.unitsPerEm)) div 16)
  let count = min(buf.len, min(buf.info.len, buf.pos.len))
  var base = -1
  for i in 0 ..< count:
    let glyph = buf.info[i]
    if not (glyph.isUnicodeMark() or glyph.isHidden() or glyph.isInfoDefaultIgnorable()):
      if base >= 0 and i > base + 1:
        buf.positionFallbackCluster(sf, base, i, gap, adjust)
      base = i
  if base >= 0 and count > base + 1:
    buf.positionFallbackCluster(sf, base, count, gap, adjust)

proc fallbackPositionMarks*(buf: var Buffer, sf: ShaperFont) =
  ## Positions marks around a base glyph when no layout table positioned them.
  buf.fallbackPositionMarks(sf, buf.direction.isForward())

proc finalizeGlyphFlags(buf: var Buffer) =
  # Break and concatenation safety apply to the entire output cluster.
  let produceTatweel = buf.flags.contains(ProduceSafeToInsertTatweel)
  var allowed = GlyphFlags(DefinedGlyphFlagBits)
  if not buf.flags.contains(ProduceUnsafeToConcat):
    allowed = allowed and not UnsafeToConcat
  if not produceTatweel:
    allowed = allowed and not SafeToInsertTatweel

  let count = min(buf.len, buf.info.len)
  var first = 0
  while first < count:
    let cluster = buf.info[first].cluster
    var flags = buf.info[first].flagsOf()
    var after = first + 1
    while after < count and buf.info[after].cluster == cluster:
      flags = flags or buf.info[after].flagsOf()
      inc after

    if produceTatweel and flags.isSafeToInsertTatweel():
      if flags.isUnsafeToBreak():
        flags = flags and not SafeToInsertTatweel
      else:
        flags = flags or UnsafeToBreak or UnsafeToConcat
    let mask = uint32(flags and allowed)
    for i in first ..< after:
      buf.info[i].mask = (buf.info[i].mask and not DefinedGlyphFlagBits) or mask
    first = after

proc shapePlan*(font: ShaperFont, buf: var Buffer,
    features: openArray[Feature]): ShapePlan =
  ## Guesses segment properties and builds a plan. The script tag
  ## prefers the current-spec xxx2 tag (xxx3 first) when the font
  ## carries it, mirroring harfrust script resolution.
  buf.guessSegmentProperties()
  var scriptTag = scriptTagForBuffer(buf)
  let gsubOpt = font.cachedGsub()
  if gsubOpt.isSome and buf.script.isSome:
    scriptTag = chooseGsubScript(gsubOpt.get, buf.script, scriptTag)
  newShapePlan(scriptTag, langTagForBuffer(buf), features)

proc shapeWithPlan*(font: ShaperFont, buf: var Buffer, plan: ShapePlan) =
  ## Shapes with a prebuilt plan.
  buf.guessSegmentProperties()
  let sf = font
  # Layout tables are parsed before normalization: shaper selection
  # (Hebrew composition) and the GPOS-mark gate need them upfront.
  # Parsed once per shaper (see cachedGsub); re-parsing per shape call
  # cost milliseconds on large fonts.
  let gsubOpt = sf.cachedGsub()
  let gposOpt = sf.cachedGpos()
  let morxOpt = sf.cachedMorx()
  var shaper = shaperForBuffer(buf, gsubOpt, plan.scriptTag)
  # AAT morx replaces OpenType shaping, like harfrust's DUMBER shaper
  # downgrade: complex shapers stand down when morx applies.
  let useMorx = morxOpt.isSome and
    (buf.direction.isHorizontal() or gsubOpt.isNone)
  if useMorx and shaper != skDefault:
    shaper = skDefault
  let useArabic = shaper == skArabic
  var hasGposMark = false
  if gposOpt.isSome:
    hasGposMark = gposHasMark(gposOpt.get, plan.scriptTag, plan.langTag)
  buf.allocateUnicodeVars()
  var scratch = buf.scratchFlags
  for i in 0 ..< buf.len:
    if i < buf.info.len:
      buf.info[i].initUnicodeProps(scratch)
  buf.scratchFlags = scratch
  insertDottedCircle(buf)
  formClusters(buf)
  # TODO: ensure_native_direction, per-syllable matching.
  if shaper == skHangul:
    # Hangul syllable processing happens on codepoints, pre-normalize
    # (its normalization preference is None).
    buf.preprocessHangul(sf)
  if shaper == skThai:
    # SARA AM split (always) and PUA fallback shaping (Thai fonts
    # without Thai GSUB only) happen on codepoints, pre-normalize.
    var hasThaiGsub = false
    if gsubOpt.isSome:
      hasThaiGsub = gsubHasThai(gsubOpt.get)
    buf.preprocessThai(sf, hasThaiGsub)
  if shaper == skIndic or shaper == skUse:
    # Vowel-constraint splits happen on codepoints, pre-normalize.
    buf.preprocessVowelConstraints()
  var nctx = sf.normalizeContextFor()
  if shaper == skHebrew:
    nctx.composeFn = hebrewComposeFn(hasGposMark)
    let hebrewReorder: ReorderMarksFn = proc(b: var Buffer, first,
        last: int) {.closure.} =
      b.reorderMarksHebrew(first, last)
    nctx.reorderMarks = some(hebrewReorder)
  if shaper == skIndic:
    nctx.decomposeFn = indicDecompose
    nctx.composeFn = indicCompose
  if shaper == skKhmer:
    nctx.decomposeFn = khmerDecompose
    nctx.composeFn = khmerCompose
  if shaper == skUse:
    nctx.composeFn = useCompose
  let nmMode =
    if shaper == skHangul: nmNone
    elif shaper == skIndic or shaper == skKhmer or shaper == skMyanmar or
        shaper == skUse: nmComposedDiacriticsNoShortCircuit
    else: nmComposedDiacritics
  buf.normalize(nmMode, hasGposMark, nctx)
  buf.deallocateUnicodeVars()
  # Arabic joining + mark reordering happen on Unicode codepoints.
  var arabicMasks = ArabicMasks()
  var haveArabicMasks = false
  if useArabic:
    arabicMasks = buf.prepareArabicMasks()
    haveArabicMasks = true
    if buf.len > 1:
      buf.reorderMarksArabic(0, min(buf.len, buf.info.len))
  # Hangul jamo masks attach on codepoints, before glyph mapping.
  var hangulMasks = HangulMasks()
  var haveHangulMasks = false
  if shaper == skHangul:
    hangulMasks = buf.prepareHangulMasks()
    buf.setupMasksHangul(hangulMasks)
    haveHangulMasks = true
  if shaper == skIndic:
    # Syllabic categories attach on codepoints, before glyph mapping.
    buf.setupIndicProperties()
  if shaper == skKhmer:
    # Khmer categories attach on codepoints, before glyph mapping.
    buf.setupKhmerProperties()
  if shaper == skMyanmar:
    # Myanmar categories attach on codepoints, before glyph mapping.
    buf.setupMyanmarProperties()
  if shaper == skUse:
    # USE categories attach on codepoints, before glyph mapping.
    for i in 0 ..< min(buf.len, buf.info.len):
      buf.info[i].setUseCategory(useGetCategory(int(buf.info[i].glyphId)))
  buf.mapGlyphsFast()
  buf.setContentType(some(contentGlyphs))
  buf.allocateGsubGposVars()
  synthesizeGlyphClasses(buf)
  if useMorx and morxOpt.isSome:
    let featOpt = sf.cachedFeat()
    let featList = if featOpt.isSome: featOpt.get else: newSeq[FeatEntry]()
    let amap = compileAatMap(morxOpt.get.chains, featList, plan.features)
    buf.applyMorx(morxOpt.get, amap, uint32(sf.font.numGlyphs))
    buf.removeDeletedGlyphs()
  elif useArabic and haveArabicMasks:
    if gsubOpt.isSome:
      buf.applyArabicGsub(gsubOpt.get, plan.scriptTag, plan.langTag,
        plan.features, sf, arabicMasks)
    else:
      buf.applyArabicFallback(sf, arabicMasks)
  elif shaper == skHangul and haveHangulMasks:
    if gsubOpt.isSome:
      buf.applyHangulGsub(gsubOpt.get, plan.scriptTag, plan.langTag,
        plan.features, hangulMasks)
    # Without GSUB there is nothing to apply: decomposition already
    # happened in preprocessing.
  elif shaper == skIndic:
    if gsubOpt.isSome:
      var indicPlan = newIndicShapePlan(gsubOpt.get, plan.scriptTag,
        plan.langTag, buf.script)
      buf.applyIndicGsub(sf, gsubOpt.get, plan.scriptTag, plan.langTag,
        plan.features, indicPlan)
    else:
      buf.clearSyllables()
  elif shaper == skKhmer:
    if gsubOpt.isSome:
      var khmerPlan = newKhmerShapePlan(gsubOpt.get, plan.scriptTag,
        plan.langTag)
      buf.applyKhmerGsub(sf, gsubOpt.get, plan.scriptTag, plan.langTag,
        plan.features, khmerPlan)
    else:
      buf.clearSyllables()
  elif shaper == skMyanmar:
    if gsubOpt.isSome:
      buf.applyMyanmarGsub(sf, gsubOpt.get, plan.scriptTag,
        plan.langTag, plan.features)
    else:
      buf.clearSyllables()
  elif shaper == skUse:
    if gsubOpt.isSome:
      var usePlan = newUseShapePlan()
      buf.applyUseGsub(sf, gsubOpt.get, plan.scriptTag, plan.langTag,
        plan.features, usePlan)
    else:
      buf.clearSyllables()
  else:
    if gsubOpt.isSome:
      buf.applyGsubFeatures(gsubOpt.get, plan.scriptTag, plan.langTag,
        plan.features)
  buf.hideDefaultIgnorables(sf)
  buf.clearPositions()
  buf.positionStart()
  setBaseAdvances(buf, sf)
  if (buf.scratchFlags and ScratchFlagHasSpaceFallback) != 0:
    buf.setFallbackSpaceAdvances(sf)
  if gposOpt.isSome:
    if useArabic:
      buf.applyDefaultGpos(gposOpt.get, plan.scriptTag, plan.langTag,
        plan.features, sf.scale, sf.font.gdefVarStore, sf.varCoords)
    else:
      buf.applyGposFeatures(gposOpt.get, plan.scriptTag, plan.langTag,
        plan.features, sf.scale, sf.font.gdefVarStore, sf.varCoords)
  # Legacy `kern` table, mirroring harfrust position_by_plan: it runs
  # after GPOS when kerning was requested but GPOS supplied no kern
  # feature for the script.
  let kernTag = if buf.direction.isHorizontal(): tagFromStr("kern")
    else: tagFromStr("vkrn")
  var kernRequested = false
  for f in plan.features:
    if f.tag.toU32() == kernTag.toU32() and f.value != 0u32:
      kernRequested = true
      break
  var kernRan = false
  var hasCrossKern = false
  if kernRequested:
    let kernOpt = sf.cachedKern()
    if kernOpt.isSome and kernOpt.get.subtables.len > 0:
      var hasGposKern = false
      if gposOpt.isSome:
        hasGposKern = gposLookupsForTag(gposOpt.get, plan.scriptTag,
          plan.langTag, kernTag.toU32()).len > 0
      if not hasGposKern:
        for sub in kernOpt.get.subtables:
          if sub.crossStream:
            hasCrossKern = true
        buf.applyKernTable(kernOpt.get, KernWalkMask, sf.scale)
        kernRan = true
  # Fallback mark positioning runs only when neither GPOS nor legacy
  # kern positioning applied, mirroring harfrust position_by_plan
  # (adjust_mark_positioning_when_zeroing). The Thai, Indic, Khmer,
  # Myanmar, and USE shapers (like the other syllabic shapers) opt out
  # of fallback positioning.
  let fallbackAllowed = not gposOpt.isSome and shaper != skThai and
    shaper != skIndic and shaper != skKhmer and shaper != skMyanmar and
    shaper != skUse and (not kernRan or not hasCrossKern)
  # Attachment offsets use the final advances, including zero-width marks.
  if not useMorx:
    let adjust = gposOpt.isNone and (not kernRan or not hasCrossKern) and
      buf.direction.isForward()
    buf.zeroMarkWidths(adjust, sf.glyphClasses())
  buf.zeroWidthDefaultIgnorables()
  buf.propagateAttachmentOffsets()
  if fallbackAllowed:
    buf.recategorizeMarks()
    buf.fallbackPositionMarks(sf, not useMorx and buf.direction.isForward())
  if buf.direction.isBackward():
    buf.reverse()
  if useArabic:
    # stch justification expands recorded stretch runs after the visual
    # reorder, mirroring harfrust postprocess_glyphs_arabic.
    applyStch(sf, buf)
  buf.finalizeGlyphFlags()
  buf.deallocateGsubGposVars()

proc shape*(font: ShaperFont, buf: var Buffer,
    features: openArray[Feature] = []) =
  ## Plans and shapes in one call.
  let plan = shapePlan(font, buf, features)
  shapeWithPlan(font, buf, plan)
