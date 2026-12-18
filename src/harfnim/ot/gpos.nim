## GPOS positioning tables, ported from harfrust `ot/lookup/gpos.rs`.
##
## Scope: static and variable fonts. ValueRecord device offsets that
## reference VariationIndex tables apply GDEF variation deltas at the
## active normalized coordinates; plain Device tables (hinting) are
## ignored, as are anchor contour points.
## Wide (24-bit, beyond-64K) formats 3/4 and coverage/class 3/4 are
## supported. Extension (type 9) flattens inner SinglePos, PairPos,
## cursive, mark attachments, and contextual positioning (types 7/8
## share the GSUB SequenceContext/ChainedSequenceContext layouts and
## rule engine).

import std/options

import ../buildmode
import ../oncecell
import ../sfnt
import ../varstore
import ./coverage
import ./gsub

export coverage
export gsub

const
  GposSinglePos* = 1u16
  GposPairPos* = 2u16
  GposCursivePos* = 3u16
  GposMarkBasePos* = 4u16
  GposMarkLigPos* = 5u16
  GposMarkMarkPos* = 6u16
  GposContextPos* = 7u16
  GposChainedContextPos* = 8u16
  GposExtensionPos* = 9u16

  ValueXPlacement* = 0x0001u16
  ValueYPlacement* = 0x0002u16
  ValueXAdvance* = 0x0004u16
  ValueYAdvance* = 0x0008u16
  ValueXPlacementDevice* = 0x0010u16
  ValueYPlacementDevice* = 0x0020u16
  ValueXAdvanceDevice* = 0x0040u16
  ValueYAdvanceDevice* = 0x0080u16

type
  ValueRecord* = object
    ## GPOS value record with variation indexes.
    format*: uint16
    ## Value format bits.
    xPlacement*: int32
    ## Horizontal placement.
    yPlacement*: int32
    ## Vertical placement.
    xAdvance*: int32
    ## Horizontal advance.
    yAdvance*: int32
    ## Vertical advance.
    ## Per-value VariationIndex (outer << 16 | inner), in
    ## xPlacement/yPlacement/xAdvance/yAdvance order;
    ## NoVariationIndex when the value does not vary.
    varIndex*: array[4, uint32]
    ## Per-value variation indexes.

  Anchor* = object
    ## Attachment anchor point.
    format*: uint16
    ## Anchor format.
    x*: int32
    ## Horizontal position.
    y*: int32
    ## Vertical position.

  SinglePos* = object
    ## Single glyph positioning.
    coverage*: Coverage
    ## Covered glyphs.
    format*: uint16
    ## Value format.
    values*: seq[ValueRecord]
    ## Adjustments per coverage index.

  PairValue* = tuple[first, second: ValueRecord]
    ## Pair adjustments for first and second glyph.

  PairSet* = object
    ## Pair positioning set for one first glyph.
    seconds*: seq[uint32]
    ## Second glyph ids.
    values*: seq[PairValue]
    ## Adjustments per second glyph.

  PairPos* = object
    ## Pairwise kerning.
    coverage*: Coverage
    ## Covered first glyphs.
    format*: uint16
    ## Table format.
    format1*: uint16
    ## First glyph value format.
    format2*: uint16
    ## Second glyph value format.
    pairSets*: seq[PairSet]
    ## Pair sets for format 1.
    classDef1*: ClassDef
    ## First glyph classes for format 2.
    classDef2*: ClassDef
    ## Second glyph classes for format 2.
    class1Count*: uint16
    ## First class count.
    class2Count*: uint16
    ## Second class count.
    matrix*: seq[PairValue]
    ## Class pair matrix for format 2.

  GposLookupKind* = enum
    ## GPOS subtable kind.
    pkSingle
    ## Single positioning.
    pkPair
    ## Pair positioning.
    pkCursive
    ## Cursive attachment.
    pkMarkBase
    ## Mark to base attachment.
    pkMarkLig
    ## Mark to ligature attachment.
    pkMarkMark
    ## Mark to mark attachment.
    pkContext
    ## Contextual positioning.
    pkChain
    ## Chained contextual positioning.
    pkOther
    ## Unsupported positioning type.

  PosLookupEntry* = tuple[kind: GposLookupKind, index: int]
    ## Subtable reference in application order.

  PosInputFilter* = InputFilter
    ## First-glyph coverage of one parsed GPOS lookup.

  MarkSub* = object
    ## Mark-to-base / mark-to-mark shared layout: mark coverage drives the
    ## index, base coverage selects the attachment target.
    markCoverage*: Coverage
    ## Covered marks.
    baseCoverage*: Coverage
    ## Candidate bases.
    classCount*: uint16
    ## Mark class count.
    markClasses*: seq[uint16]
    ## Class per mark.
    markAnchors*: seq[Anchor]
    ## Anchor per mark.
    baseCount*: int
    ## Base count.
    baseAnchors*: seq[Anchor]
    ## Anchors per base and class.

  LigSub* = object
    ## Mark to ligature attachment.
    markCoverage*: Coverage
    ## Covered marks.
    ligCoverage*: Coverage
    ## Covered ligatures.
    classCount*: uint16
    ## Mark class count.
    markClasses*: seq[uint16]
    ## Class per mark.
    markAnchors*: seq[Anchor]
    ## Anchor per mark.
    ligCount*: int
    ## Ligature count.
    # Per-ligature component anchor rows, flattened with offsets.
    compOffsets*: seq[int]
    ## Component anchor row offsets.
    compCounts*: seq[int]
    ## Component counts per ligature.
    compAnchors*: seq[Anchor]
    ## Component anchors.

  CursiveSub* = object
    ## Cursive attachment.
    coverage*: Coverage
    ## Covered glyphs.
    entryAnchors*: seq[Anchor]
    ## Entry anchors.
    exitAnchors*: seq[Anchor]
    ## Exit anchors.

  PosLookup* = object
    ## One positioning lookup with flattened extensions.
    lookupType*: uint16
    ## OpenType lookup type.
    lookupFlag*: uint16
    ## Lookup flags.
    markFilteringSet*: uint16
    ## Mark filtering set index.
    singlePos*: seq[SinglePos]
    ## Single positioning subtables.
    pairPos*: seq[PairPos]
    ## Pair positioning subtables.
    cursivePos*: seq[CursiveSub]
    ## Cursive subtables.
    markBasePos*: seq[MarkSub]
    ## Mark to base subtables.
    markLigPos*: seq[LigSub]
    ## Mark to ligature subtables.
    markMarkPos*: seq[MarkSub]
    ## Mark to mark subtables.
    contextPos*: seq[ContextSubst]
    ## Context positioning subtables.
    chainPos*: seq[ChainContextSubst]
    ## Chained context subtables.
    order*: seq[PosLookupEntry]
    ## Subtables in application order.

  ParsedPosLookup = object
    # A lookup parsed on first use, with its first-glyph filter.
    lookup: PosLookup
    filter: PosInputFilter

  PosLookupSlot = object
    # Deferred state of one lookup in a table parsed from a font.
    peeked: OnceCell[PosInputFilter]
    ## Filter read from the bytes before the lookup is parsed.
    parsed: OnceCell[ParsedPosLookup]

  GposTable = object
    scripts: seq[tuple[tag: uint32, script: ScriptTable]]
    features: seq[tuple[tag: uint32, lookups: seq[uint16]]]
    lookups: seq[PosLookup]
    font: SfntFont
    lookupBase: int
    offsets: seq[int]
    slots: seq[PosLookupSlot]

  GposData* = object
    ## Parsed GPOS table, shared by copies like `GsubData`. Deferred
    ## lookup bodies are parsed and published once through `gposLookup`.
    ## A default `GposData` holds no table (`isNil`).
    data: Box[GposTable]

const TagGpos = 0x47504F53u32

template table(g: GposData): lent GposTable =
  g.data.unsafeGet()

proc initGposData*(
    scripts: seq[tuple[tag: uint32, script: ScriptTable]] = @[],
    features: seq[tuple[tag: uint32, lookups: seq[uint16]]] = @[],
    lookups: seq[PosLookup] = @[],
): GposData =
  ## Builds a table from parsed parts. Every lookup is used as given.
  GposData(
    data: box(GposTable(scripts: scripts, features: features, lookups: lookups))
  )

proc isNil*(g: GposData): bool {.inline.} =
  ## True for a default `GposData` that holds no table.
  g.data.isEmpty

proc `==`*(a, b: GposData): bool {.inline.} =
  ## True when both handles share one parsed table.
  sameBox(a.data, b.data)

proc scripts*(g: GposData): lent seq[tuple[tag: uint32, script: ScriptTable]] {.inline.} =
  ## Script records.
  g.table.scripts

proc features*(g: GposData): lent seq[tuple[tag: uint32, lookups: seq[uint16]]] {.inline.} =
  ## Features with lookup indices.
  g.table.features

proc lookups*(g: GposData): lent seq[PosLookup] {.inline.} =
  ## Lookups of a table built by `parseGposTable` or `initGposData`. Empty
  ## for a table parsed from a font: use `gposLookup`.
  g.table.lookups

proc font*(g: GposData): lent SfntFont {.inline.} =
  ## Font whose bytes hold deferred lookup bodies.
  g.table.font

proc lookupBase*(g: GposData): int {.inline.} =
  ## Lookup list base offset.
  g.table.lookupBase

proc offsets*(g: GposData): lent seq[int] {.inline.} =
  ## Per lookup table offsets of a table parsed from a font.
  g.table.offsets

iterator entries*(lookup: PosLookup): PosLookupEntry =
  ## Order entries whose subtable exists. Parsed lookups always match;
  ## a lookup built by hand can name a missing subtable, which is skipped.
  for e in lookup.order:
    let n =
      case e.kind
      of pkSingle: lookup.singlePos.len
      of pkPair: lookup.pairPos.len
      of pkCursive: lookup.cursivePos.len
      of pkMarkBase: lookup.markBasePos.len
      of pkMarkLig: lookup.markLigPos.len
      of pkMarkMark: lookup.markMarkPos.len
      of pkContext: lookup.contextPos.len
      of pkChain: lookup.chainPos.len
      of pkOther: 0
    if e.kind == pkOther or (e.index >= 0 and e.index < n):
      yield e

iterator firstCoverages*(lookup: PosLookup): lent Coverage =
  for e in lookup.entries:
    case e.kind
    of pkSingle: yield lookup.singlePos[e.index].coverage
    of pkPair: yield lookup.pairPos[e.index].coverage
    of pkCursive: yield lookup.cursivePos[e.index].coverage
    of pkMarkBase: yield lookup.markBasePos[e.index].markCoverage
    of pkMarkLig: yield lookup.markLigPos[e.index].markCoverage
    of pkMarkMark: yield lookup.markMarkPos[e.index].markCoverage
    of pkContext:
      template sub: untyped = lookup.contextPos[e.index]
      if sub.format in [3'u16, 6'u16]:
        if sub.coverages.len > 0: yield sub.coverages[0]
      else:
        yield sub.coverage
    of pkChain:
      template sub: untyped = lookup.chainPos[e.index]
      if sub.format == 3:
        if sub.inputCoverages.len > 0: yield sub.inputCoverages[0]
      else:
        yield sub.coverage
    of pkOther: discard

when uncheckedShaping:
  # Wrapping signed overflow, not C undefined behavior, in position math.
  {.localPassC: "-fwrapv".}
  {.push checks: off.}
proc cachedInputFilter*(gpos: GposData, idx: int): lent InputFilter {.inline.} =
  ## The filter of a lookup parsed through `gposLookup`, else the filter
  ## peeked by `gposInputFilter`, else accept all.
  if idx >= 0 and idx < gpos.table.slots.len:
    template slot: untyped = gpos.data.sharedVar.slots[idx]
    let p = slot.parsed.peek()
    if p != nil:
      return p.filter
    let q = slot.peeked.peek()
    if q != nil:
      return q[]
  unfilteredInput
when uncheckedShaping:
  {.pop.}

proc valueRecordLen*(format: uint16): int =
  ## Counts value bytes for a value format.
  var n = 0
  var f = format
  while f != 0u16:
    n += int(f and 1u16)
    f = f shr 1
  n * 2

proc parseValueRecord*(bytes: openArray[uint8], off: int,
    format: uint16, parentBase: int): ValueRecord =
  ## Parses base values plus per-value device/VariationIndex offsets.
  ## Device offsets resolve against `parentBase` (the immediate parent
  ## table: SinglePos/PairPosFormat2 subtable, or PairSet); a
  ## VariationIndex table (deltaFormat 0x8000) yields a packed index,
  ## anything else (device tables, NULL, malformed) keeps the
  ## NoVariationIndex sentinel.
  result = ValueRecord(format: format, varIndex: [NoVariationIndex,
    NoVariationIndex, NoVariationIndex, NoVariationIndex])
  if off < 0:
    return result
  var p = off
  if (format and ValueXPlacement) != 0u16:
    if p + 2 > bytes.len:
      return ValueRecord(format: format, varIndex: result.varIndex)
    result.xPlacement = int32(readI16(bytes, p))
    p += 2
  if (format and ValueYPlacement) != 0u16:
    if p + 2 > bytes.len:
      return ValueRecord(format: format, varIndex: result.varIndex)
    result.yPlacement = int32(readI16(bytes, p))
    p += 2
  if (format and ValueXAdvance) != 0u16:
    if p + 2 > bytes.len:
      return ValueRecord(format: format, varIndex: result.varIndex)
    result.xAdvance = int32(readI16(bytes, p))
    p += 2
  if (format and ValueYAdvance) != 0u16:
    if p + 2 > bytes.len:
      return ValueRecord(format: format, varIndex: result.varIndex)
    result.yAdvance = int32(readI16(bytes, p))
    p += 2
  const deviceBits = [ValueXPlacementDevice, ValueYPlacementDevice,
    ValueXAdvanceDevice, ValueYAdvanceDevice]
  for k in 0 ..< 4:
    if (format and deviceBits[k]) == 0u16:
      continue
    if p + 2 > bytes.len:
      return result
    let devOff = int(readU16(bytes, p))
    p += 2
    if devOff == 0 or parentBase < 0:
      continue
    let t = parentBase + devOff
    # VariationIndex table: outer, inner, then deltaFormat 0x8000.
    # Anything else is a hinting device table (ignored) or malformed.
    if t < 0 or t + 6 > bytes.len:
      continue
    if readU16(bytes, t + 4) != 0x8000u16:
      continue
    let outer = uint32(readU16(bytes, t))
    let inner = uint32(readU16(bytes, t + 2))
    result.varIndex[k] = (outer shl 16) or inner

proc parseAnchor*(bytes: openArray[uint8], off: int): Anchor =
  ## Parses one anchor, format 0 when absent.
  if off <= 0 or off + 6 > bytes.len:
    return Anchor(format: 0u16)
  let format = readU16(bytes, off)
  if format == 1u16 or format == 2u16:
    if off + 6 > bytes.len:
      return Anchor(format: format)
    # Format 2 appends an anchorPoint index into the glyph outline;
    # without outline parsing we use the raw x/y (TODO).
    Anchor(format: format, x: int32(readI16(bytes, off + 2)),
      y: int32(readI16(bytes, off + 4)))
  elif format == 3u16:
    if off + 6 > bytes.len:
      return Anchor(format: format)
    # Format 3 appends device-table offsets (TODO, hinting only).
    Anchor(format: format, x: int32(readI16(bytes, off + 2)),
      y: int32(readI16(bytes, off + 4)))
  else:
    Anchor(format: 0u16)

proc parseSinglePos*(bytes: openArray[uint8], off: int): SinglePos =
  ## Parses single positioning formats 1 and 2 plus wide 3 and 4.
  if off + 6 > bytes.len:
    raise newException(FontError, "short SinglePos table")
  let format = readU16(bytes, off)
  if format == 1u16:
    let covOff = int(readU16(bytes, off + 2))
    let coverage = parseCoverage(bytes, off + covOff)
    let valueFormat = readU16(bytes, off + 4)
    let recLen = valueRecordLen(valueFormat)
    if off + 6 + recLen > bytes.len:
      raise newException(FontError, "short SinglePosFormat1 table")
    let v = parseValueRecord(bytes, off + 6, valueFormat, off)
    SinglePos(coverage: coverage, format: 1u16, values: @[v])
  elif format == 2u16:
    let covOff = int(readU16(bytes, off + 2))
    let coverage = parseCoverage(bytes, off + covOff)
    let valueFormat = readU16(bytes, off + 4)
    if off + 8 > bytes.len:
      raise newException(FontError, "short SinglePosFormat2 table")
    let count = int(readU16(bytes, off + 6))
    let recLen = valueRecordLen(valueFormat)
    if off + 8 + count * recLen > bytes.len:
      raise newException(FontError, "short SinglePosFormat2 table")
    var vals = newSeq[ValueRecord](count)
    for i in 0 ..< count:
      vals[i] = parseValueRecord(bytes, off + 8 + i * recLen, valueFormat, off)
    SinglePos(coverage: coverage, format: 2u16, values: vals)
  elif format == 3u16:
    if off + 10 > bytes.len:
      raise newException(FontError, "short SinglePosFormat3 table")
    let covOff = readOffset32(bytes, off + 2)
    let coverage =
      if covOff == 0: noCoverage()
      else: parseCoverage(bytes, off + covOff)
    let valueFormat = readU16(bytes, off + 6)
    let recLen = valueRecordLen(valueFormat)
    if off + 8 + recLen > bytes.len:
      raise newException(FontError, "short SinglePosFormat3 table")
    let v = parseValueRecord(bytes, off + 8, valueFormat, off)
    SinglePos(coverage: coverage, format: 3u16, values: @[v])
  elif format == 4u16:
    if off + 13 > bytes.len:
      raise newException(FontError, "short SinglePosFormat4 table")
    let covOff = readOffset32(bytes, off + 2)
    let coverage =
      if covOff == 0: noCoverage()
      else: parseCoverage(bytes, off + covOff)
    let valueFormat = readU16(bytes, off + 6)
    let count = int(readU24(bytes, off + 8))
    let recLen = valueRecordLen(valueFormat)
    if off + 11 + count * recLen > bytes.len:
      raise newException(FontError, "short SinglePosFormat4 table")
    var vals = newSeq[ValueRecord](count)
    for i in 0 ..< count:
      vals[i] = parseValueRecord(bytes, off + 11 + i * recLen, valueFormat, off)
    SinglePos(coverage: coverage, format: 4u16, values: vals)
  else:
    raise newException(FontError, "unsupported SinglePos format")

proc parsePairSet(bytes: openArray[uint8], off: int, format1,
    format2: uint16): PairSet =
  # Parses one pair set.
  if off + 2 > bytes.len:
    raise newException(FontError, "short PairSet table")
  let count = int(readU16(bytes, off))
  let len1 = valueRecordLen(format1)
  let len2 = valueRecordLen(format2)
  let recLen = 2 + len1 + len2
  if off + 2 + count * recLen > bytes.len:
    raise newException(FontError, "short PairSet table")
  var seconds = newSeq[uint32](count)
  var values = newSeq[PairValue](count)
  for i in 0 ..< count:
    let base = off + 2 + i * recLen
    seconds[i] = uint32(readU16(bytes, base))
    values[i] = (parseValueRecord(bytes, base + 2, format1, off),
      parseValueRecord(bytes, base + 2 + len1, format2, off))
  PairSet(seconds: seconds, values: values)

proc parsePairSet24(bytes: openArray[uint8], off: int, format1,
    format2: uint16): PairSet =
  # Parses one 24 bit pair set.
  if off + 3 > bytes.len:
    raise newException(FontError, "short PairSet table")
  let count = int(readU24(bytes, off))
  let len1 = valueRecordLen(format1)
  let len2 = valueRecordLen(format2)
  let recLen = 3 + len1 + len2
  if off + 3 + count * recLen > bytes.len:
    raise newException(FontError, "short PairSet table")
  var seconds = newSeq[uint32](count)
  var values = newSeq[PairValue](count)
  for i in 0 ..< count:
    let base = off + 3 + i * recLen
    seconds[i] = readU24(bytes, base)
    values[i] = (parseValueRecord(bytes, base + 3, format1, off),
      parseValueRecord(bytes, base + 3 + len1, format2, off))
  PairSet(seconds: seconds, values: values)

proc parsePairPos*(bytes: openArray[uint8], off: int): PairPos =
  ## Parses pair positioning formats 1 and 2 plus wide 3 and 4.
  if off + 10 > bytes.len:
    raise newException(FontError, "short PairPos table")
  let format = readU16(bytes, off)
  if format == 1u16:
    let covOff = int(readU16(bytes, off + 2))
    let coverage = parseCoverage(bytes, off + covOff)
    let format1 = readU16(bytes, off + 4)
    let format2 = readU16(bytes, off + 6)
    let setCount = int(readU16(bytes, off + 8))
    if off + 10 + setCount * 2 > bytes.len:
      raise newException(FontError, "short PairPosFormat1 table")
    var sets: seq[PairSet] = @[]
    for i in 0 ..< setCount:
      let soff = int(readU16(bytes, off + 10 + i * 2))
      if soff == 0:
        sets.add(PairSet(seconds: @[], values: @[]))
      else:
        sets.add(parsePairSet(bytes, off + soff, format1, format2))
    PairPos(coverage: coverage, format: 1u16, format1: format1,
      format2: format2, pairSets: sets, classDef1: noClassDef(),
      classDef2: noClassDef(), class1Count: 0u16, class2Count: 0u16,
      matrix: @[])
  elif format == 2u16:
    if off + 16 > bytes.len:
      raise newException(FontError, "short PairPosFormat2 table")
    let covOff = int(readU16(bytes, off + 2))
    let coverage = parseCoverage(bytes, off + covOff)
    let format1 = readU16(bytes, off + 4)
    let format2 = readU16(bytes, off + 6)
    let class1Off = int(readU16(bytes, off + 8))
    let class2Off = int(readU16(bytes, off + 10))
    let classDef1 =
      if class1Off == 0: noClassDef()
      else: parseClassDef(bytes, off + class1Off)
    let classDef2 =
      if class2Off == 0: noClassDef()
      else: parseClassDef(bytes, off + class2Off)
    let class1Count = readU16(bytes, off + 12)
    let class2Count = readU16(bytes, off + 14)
    let len1 = valueRecordLen(format1)
    let len2 = valueRecordLen(format2)
    let recLen = len1 + len2
    let count = int(class1Count) * int(class2Count)
    if off + 16 + count * recLen > bytes.len:
      raise newException(FontError, "short PairPosFormat2 table")
    var matrix = newSeq[PairValue](count)
    for i in 0 ..< count:
      let base = off + 16 + i * recLen
      matrix[i] = (parseValueRecord(bytes, base, format1, off),
        parseValueRecord(bytes, base + len1, format2, off))
    PairPos(coverage: coverage, format: 2u16, format1: format1,
      format2: format2, pairSets: @[], classDef1: classDef1,
      classDef2: classDef2, class1Count: class1Count,
      class2Count: class2Count, matrix: matrix)
  elif format == 3u16:
    if off + 13 > bytes.len:
      raise newException(FontError, "short PairPosFormat3 table")
    let covOff = readOffset32(bytes, off + 2)
    let coverage =
      if covOff == 0: noCoverage()
      else: parseCoverage(bytes, off + covOff)
    let format1 = readU16(bytes, off + 6)
    let format2 = readU16(bytes, off + 8)
    let setCount = int(readU24(bytes, off + 10))
    if off + 13 + setCount * 3 > bytes.len:
      raise newException(FontError, "short PairPosFormat3 table")
    var sets: seq[PairSet] = @[]
    for i in 0 ..< setCount:
      let soff = readOffset24(bytes, off + 13 + i * 3)
      if soff == 0:
        sets.add(PairSet(seconds: @[], values: @[]))
      else:
        sets.add(parsePairSet24(bytes, off + soff, format1, format2))
    PairPos(coverage: coverage, format: 3u16, format1: format1,
      format2: format2, pairSets: sets, classDef1: noClassDef(),
      classDef2: noClassDef(), class1Count: 0u16, class2Count: 0u16,
      matrix: @[])
  elif format == 4u16:
    if off + 22 > bytes.len:
      raise newException(FontError, "short PairPosFormat4 table")
    let covOff = readOffset32(bytes, off + 2)
    let coverage =
      if covOff == 0: noCoverage()
      else: parseCoverage(bytes, off + covOff)
    let format1 = readU16(bytes, off + 6)
    let format2 = readU16(bytes, off + 8)
    let class1Off = readOffset32(bytes, off + 10)
    let class2Off = readOffset32(bytes, off + 14)
    let classDef1 =
      if class1Off == 0: noClassDef()
      else: parseClassDef(bytes, off + class1Off)
    let classDef2 =
      if class2Off == 0: noClassDef()
      else: parseClassDef(bytes, off + class2Off)
    let class1Count = readU16(bytes, off + 18)
    let class2Count = readU16(bytes, off + 20)
    let len1 = valueRecordLen(format1)
    let len2 = valueRecordLen(format2)
    let recLen = len1 + len2
    let count = int(class1Count) * int(class2Count)
    if off + 22 + count * recLen > bytes.len:
      raise newException(FontError, "short PairPosFormat4 table")
    var matrix = newSeq[PairValue](count)
    for i in 0 ..< count:
      let base = off + 22 + i * recLen
      matrix[i] = (parseValueRecord(bytes, base, format1, off),
        parseValueRecord(bytes, base + len1, format2, off))
    PairPos(coverage: coverage, format: 4u16, format1: format1,
      format2: format2, pairSets: @[], classDef1: classDef1,
      classDef2: classDef2, class1Count: class1Count,
      class2Count: class2Count, matrix: matrix)
  else:
    raise newException(FontError, "unsupported PairPos format")

proc parseMarkArray(bytes: openArray[uint8], off: int,
    markClasses, markAnchorOffs: var seq[uint16],
    outCount: var int) =
  # Parses mark class and anchor offset arrays.
  if off + 2 > bytes.len:
    raise newException(FontError, "short MarkArray table")
  let count = int(readU16(bytes, off))
  if off + 2 + count * 4 > bytes.len:
    raise newException(FontError, "short MarkArray table")
  markClasses.setLen(count)
  markAnchorOffs.setLen(count)
  for i in 0 ..< count:
    markClasses[i] = readU16(bytes, off + 2 + i * 4)
    markAnchorOffs[i] = readU16(bytes, off + 4 + i * 4)
  outCount = count

proc parseMarkArray24(bytes: openArray[uint8], off: int,
    markClasses: var seq[uint16], markAnchorOffs: var seq[int],
    outCount: var int) =
  # Parses 24 bit mark class and anchor offset arrays.
  if off + 3 > bytes.len:
    raise newException(FontError, "short MarkArray table")
  let count = int(readU24(bytes, off))
  if off + 3 + count * 5 > bytes.len:
    raise newException(FontError, "short MarkArray table")
  markClasses.setLen(count)
  markAnchorOffs.setLen(count)
  for i in 0 ..< count:
    markClasses[i] = readU16(bytes, off + 3 + i * 5)
    markAnchorOffs[i] = readOffset24(bytes, off + 5 + i * 5)
  outCount = count

proc parseMarkBase*(bytes: openArray[uint8], off: int): MarkSub =
  ## Parses mark to base positioning.
  if off + 2 > bytes.len:
    raise newException(FontError, "short MarkBasePos table")
  let format = readU16(bytes, off)
  if format == 1u16:
    if off + 12 > bytes.len:
      raise newException(FontError, "short MarkBasePos table")
    let markCovOff = int(readU16(bytes, off + 2))
    let baseCovOff = int(readU16(bytes, off + 4))
    let classCount = readU16(bytes, off + 6)
    let markArrayOff = int(readU16(bytes, off + 8))
    let baseArrayOff = int(readU16(bytes, off + 10))
    let markCov = parseCoverage(bytes, off + markCovOff)
    let baseCov = parseCoverage(bytes, off + baseCovOff)
    if markArrayOff == 0 or baseArrayOff == 0:
      raise newException(FontError, "short MarkBasePos table")
    let markBase = off + markArrayOff
    var markClasses: seq[uint16] = @[]
    var markOffs: seq[uint16] = @[]
    var markCount = 0
    parseMarkArray(bytes, markBase, markClasses, markOffs, markCount)
    var markAnchors = newSeq[Anchor](markCount)
    for i in 0 ..< markCount:
      if markOffs[i] == 0u16:
        markAnchors[i] = Anchor(format: 0u16)
      else:
        markAnchors[i] = parseAnchor(bytes, markBase + int(markOffs[i]))
    let baseOff = off + baseArrayOff
    if baseOff + 2 > bytes.len:
      raise newException(FontError, "short BaseArray table")
    let baseCount = int(readU16(bytes, baseOff))
    let total = baseCount * int(classCount)
    if baseOff + 2 + total * 2 > bytes.len:
      raise newException(FontError, "short BaseArray table")
    var baseAnchors = newSeq[Anchor](total)
    for i in 0 ..< total:
      let aoff = int(readU16(bytes, baseOff + 2 + i * 2))
      if aoff == 0:
        baseAnchors[i] = Anchor(format: 0u16)
      else:
        baseAnchors[i] = parseAnchor(bytes, baseOff + aoff)
    MarkSub(markCoverage: markCov, baseCoverage: baseCov,
      classCount: classCount, markClasses: markClasses,
      markAnchors: markAnchors, baseCount: baseCount, baseAnchors: baseAnchors)
  elif format == 2u16:
    if off + 18 > bytes.len:
      raise newException(FontError, "short MarkBasePos format 2")
    let markCovOff = readOffset32(bytes, off + 2)
    let baseCovOff = readOffset32(bytes, off + 6)
    let classCount = readU16(bytes, off + 10)
    let markArrayOff = readOffset32(bytes, off + 12)
    let baseArrayOff = readOffset32(bytes, off + 16)
    let markCov =
      if markCovOff == 0: noCoverage()
      else: parseCoverage(bytes, off + markCovOff)
    let baseCov =
      if baseCovOff == 0: noCoverage()
      else: parseCoverage(bytes, off + baseCovOff)
    if markArrayOff == 0 or baseArrayOff == 0:
      raise newException(FontError, "short MarkBasePos format 2")
    let markBase = off + markArrayOff
    var markClasses: seq[uint16] = @[]
    var markOffs: seq[int] = @[]
    var markCount = 0
    parseMarkArray24(bytes, markBase, markClasses, markOffs, markCount)
    var markAnchors = newSeq[Anchor](markCount)
    for i in 0 ..< markCount:
      if markOffs[i] == 0:
        markAnchors[i] = Anchor(format: 0u16)
      else:
        markAnchors[i] = parseAnchor(bytes, markBase + markOffs[i])
    let baseOff = off + baseArrayOff
    if baseOff + 3 > bytes.len:
      raise newException(FontError, "short BaseArray table")
    let baseCount = int(readU24(bytes, baseOff))
    let total = baseCount * int(classCount)
    if baseOff + 3 + total * 3 > bytes.len:
      raise newException(FontError, "short BaseArray table")
    var baseAnchors = newSeq[Anchor](total)
    for i in 0 ..< total:
      let aoff = readOffset24(bytes, baseOff + 3 + i * 3)
      if aoff == 0:
        baseAnchors[i] = Anchor(format: 0u16)
      else:
        baseAnchors[i] = parseAnchor(bytes, baseOff + aoff)
    MarkSub(markCoverage: markCov, baseCoverage: baseCov,
      classCount: classCount, markClasses: markClasses,
      markAnchors: markAnchors, baseCount: baseCount, baseAnchors: baseAnchors)
  else:
    raise newException(FontError, "unsupported MarkBasePos format")

proc parseMarkMark*(bytes: openArray[uint8], off: int): MarkSub =
  ## Parses mark to mark positioning.
  if off + 2 > bytes.len:
    raise newException(FontError, "short MarkMarkPos table")
  let format = readU16(bytes, off)
  if format == 1u16:
    if off + 12 > bytes.len:
      raise newException(FontError, "short MarkMarkPos table")
    # Layout mirrors MarkBase: mark1 array attaches to mark2 array.
    let mark1CovOff = int(readU16(bytes, off + 2))
    let mark2CovOff = int(readU16(bytes, off + 4))
    let classCount = readU16(bytes, off + 6)
    let mark1Off = int(readU16(bytes, off + 8))
    let mark2Off = int(readU16(bytes, off + 10))
    let markCov = parseCoverage(bytes, off + mark1CovOff)
    let baseCov = parseCoverage(bytes, off + mark2CovOff)
    if mark1Off == 0 or mark2Off == 0:
      raise newException(FontError, "short MarkMarkPos table")
    let markBase = off + mark1Off
    var markClasses: seq[uint16] = @[]
    var markOffs: seq[uint16] = @[]
    var markCount = 0
    parseMarkArray(bytes, markBase, markClasses, markOffs, markCount)
    var markAnchors = newSeq[Anchor](markCount)
    for i in 0 ..< markCount:
      if markOffs[i] == 0u16:
        markAnchors[i] = Anchor(format: 0u16)
      else:
        markAnchors[i] = parseAnchor(bytes, markBase + int(markOffs[i]))
    let baseOff = off + mark2Off
    if baseOff + 2 > bytes.len:
      raise newException(FontError, "short Mark2Array table")
    let baseCount = int(readU16(bytes, baseOff))
    let total = baseCount * int(classCount)
    if baseOff + 2 + total * 2 > bytes.len:
      raise newException(FontError, "short Mark2Array table")
    var baseAnchors = newSeq[Anchor](total)
    for i in 0 ..< total:
      let aoff = int(readU16(bytes, baseOff + 2 + i * 2))
      if aoff == 0:
        baseAnchors[i] = Anchor(format: 0u16)
      else:
        baseAnchors[i] = parseAnchor(bytes, baseOff + aoff)
    MarkSub(markCoverage: markCov, baseCoverage: baseCov,
      classCount: classCount, markClasses: markClasses,
      markAnchors: markAnchors, baseCount: baseCount, baseAnchors: baseAnchors)
  elif format == 2u16:
    if off + 18 > bytes.len:
      raise newException(FontError, "short MarkMarkPos format 2")
    let mark1CovOff = readOffset32(bytes, off + 2)
    let mark2CovOff = readOffset32(bytes, off + 6)
    let classCount = readU16(bytes, off + 10)
    let mark1Off = readOffset32(bytes, off + 12)
    let mark2Off = readOffset32(bytes, off + 16)
    let markCov =
      if mark1CovOff == 0: noCoverage()
      else: parseCoverage(bytes, off + mark1CovOff)
    let baseCov =
      if mark2CovOff == 0: noCoverage()
      else: parseCoverage(bytes, off + mark2CovOff)
    if mark1Off == 0 or mark2Off == 0:
      raise newException(FontError, "short MarkMarkPos format 2")
    let markBase = off + mark1Off
    var markClasses: seq[uint16] = @[]
    var markOffs: seq[int] = @[]
    var markCount = 0
    parseMarkArray24(bytes, markBase, markClasses, markOffs, markCount)
    var markAnchors = newSeq[Anchor](markCount)
    for i in 0 ..< markCount:
      if markOffs[i] == 0:
        markAnchors[i] = Anchor(format: 0u16)
      else:
        markAnchors[i] = parseAnchor(bytes, markBase + markOffs[i])
    let baseOff = off + mark2Off
    # Mark2Array count stays u16, anchors are Offset24.
    if baseOff + 2 > bytes.len:
      raise newException(FontError, "short Mark2Array table")
    let baseCount = int(readU16(bytes, baseOff))
    let total = baseCount * int(classCount)
    if baseOff + 2 + total * 3 > bytes.len:
      raise newException(FontError, "short Mark2Array table")
    var baseAnchors = newSeq[Anchor](total)
    for i in 0 ..< total:
      let aoff = readOffset24(bytes, baseOff + 2 + i * 3)
      if aoff == 0:
        baseAnchors[i] = Anchor(format: 0u16)
      else:
        baseAnchors[i] = parseAnchor(bytes, baseOff + aoff)
    MarkSub(markCoverage: markCov, baseCoverage: baseCov,
      classCount: classCount, markClasses: markClasses,
      markAnchors: markAnchors, baseCount: baseCount, baseAnchors: baseAnchors)
  else:
    raise newException(FontError, "unsupported MarkMarkPos format")


proc parseMarkLig*(bytes: openArray[uint8], off: int): LigSub =
  ## Parses mark to ligature positioning.
  if off + 2 > bytes.len:
    raise newException(FontError, "short MarkLigPos table")
  let format = readU16(bytes, off)
  if format == 1u16:
    if off + 12 > bytes.len:
      raise newException(FontError, "short MarkLigPos table")
    let markCovOff = int(readU16(bytes, off + 2))
    let ligCovOff = int(readU16(bytes, off + 4))
    let classCount = readU16(bytes, off + 6)
    let markArrayOff = int(readU16(bytes, off + 8))
    let ligArrayOff = int(readU16(bytes, off + 10))
    let markCov = parseCoverage(bytes, off + markCovOff)
    let ligCov = parseCoverage(bytes, off + ligCovOff)
    if markArrayOff == 0 or ligArrayOff == 0:
      raise newException(FontError, "short MarkLigPos table")
    let markBase = off + markArrayOff
    var markClasses: seq[uint16] = @[]
    var markOffs: seq[uint16] = @[]
    var markCount = 0
    parseMarkArray(bytes, markBase, markClasses, markOffs, markCount)
    var markAnchors = newSeq[Anchor](markCount)
    for i in 0 ..< markCount:
      if markOffs[i] == 0u16:
        markAnchors[i] = Anchor(format: 0u16)
      else:
        markAnchors[i] = parseAnchor(bytes, markBase + int(markOffs[i]))
    let ligBase = off + ligArrayOff
    if ligBase + 2 > bytes.len:
      raise newException(FontError, "short LigatureArray table")
    let ligCount = int(readU16(bytes, ligBase))
    if ligBase + 2 + ligCount * 2 > bytes.len:
      raise newException(FontError, "short LigatureArray table")
    var compOffsets: seq[int] = @[]
    var compCounts: seq[int] = @[]
    var compAnchors: seq[Anchor] = @[]
    for li in 0 ..< ligCount:
      let attachOff = int(readU16(bytes, ligBase + 2 + li * 2))
      if attachOff == 0:
        compOffsets.add(compAnchors.len)
        compCounts.add(0)
        continue
      let compBase = ligBase + attachOff
      if compBase + 2 > bytes.len:
        raise newException(FontError, "short LigatureAttach table")
      let compCount = int(readU16(bytes, compBase))
      if compBase + 2 + compCount * int(classCount) * 2 > bytes.len:
        raise newException(FontError, "short LigatureAttach table")
      compOffsets.add(compAnchors.len)
      compCounts.add(compCount)
      for ci in 0 ..< compCount * int(classCount):
        let aoff = int(readU16(bytes, compBase + 2 + ci * 2))
        if aoff == 0:
          compAnchors.add(Anchor(format: 0u16))
        else:
          compAnchors.add(parseAnchor(bytes, compBase + aoff))
    LigSub(markCoverage: markCov, ligCoverage: ligCov, classCount: classCount,
      markClasses: markClasses, markAnchors: markAnchors, ligCount: ligCount,
      compOffsets: compOffsets, compCounts: compCounts,
      compAnchors: compAnchors)
  elif format == 2u16:
    if off + 18 > bytes.len:
      raise newException(FontError, "short MarkLigPos format 2")
    let markCovOff = readOffset32(bytes, off + 2)
    let ligCovOff = readOffset32(bytes, off + 6)
    let classCount = readU16(bytes, off + 10)
    let markArrayOff = readOffset32(bytes, off + 12)
    let ligArrayOff = readOffset32(bytes, off + 16)
    let markCov =
      if markCovOff == 0: noCoverage()
      else: parseCoverage(bytes, off + markCovOff)
    let ligCov =
      if ligCovOff == 0: noCoverage()
      else: parseCoverage(bytes, off + ligCovOff)
    if markArrayOff == 0 or ligArrayOff == 0:
      raise newException(FontError, "short MarkLigPos format 2")
    let markBase = off + markArrayOff
    var markClasses: seq[uint16] = @[]
    var markOffs: seq[int] = @[]
    var markCount = 0
    parseMarkArray24(bytes, markBase, markClasses, markOffs, markCount)
    var markAnchors = newSeq[Anchor](markCount)
    for i in 0 ..< markCount:
      if markOffs[i] == 0:
        markAnchors[i] = Anchor(format: 0u16)
      else:
        markAnchors[i] = parseAnchor(bytes, markBase + markOffs[i])
    let ligBase = off + ligArrayOff
    if ligBase + 3 > bytes.len:
      raise newException(FontError, "short LigatureArray table")
    let ligCount = int(readU24(bytes, ligBase))
    if ligBase + 3 + ligCount * 3 > bytes.len:
      raise newException(FontError, "short LigatureArray table")
    var compOffsets: seq[int] = @[]
    var compCounts: seq[int] = @[]
    var compAnchors: seq[Anchor] = @[]
    for li in 0 ..< ligCount:
      let attachOff = readOffset24(bytes, ligBase + 3 + li * 3)
      if attachOff == 0:
        compOffsets.add(compAnchors.len)
        compCounts.add(0)
        continue
      let compBase = ligBase + attachOff
      if compBase + 2 > bytes.len:
        raise newException(FontError, "short LigatureAttach table")
      let compCount = int(readU16(bytes, compBase))
      if compBase + 2 + compCount * int(classCount) * 3 > bytes.len:
        raise newException(FontError, "short LigatureAttach table")
      compOffsets.add(compAnchors.len)
      compCounts.add(compCount)
      for ci in 0 ..< compCount * int(classCount):
        let aoff = readOffset24(bytes, compBase + 2 + ci * 3)
        if aoff == 0:
          compAnchors.add(Anchor(format: 0u16))
        else:
          compAnchors.add(parseAnchor(bytes, compBase + aoff))
    LigSub(markCoverage: markCov, ligCoverage: ligCov, classCount: classCount,
      markClasses: markClasses, markAnchors: markAnchors, ligCount: ligCount,
      compOffsets: compOffsets, compCounts: compCounts,
      compAnchors: compAnchors)
  else:
    raise newException(FontError, "unsupported MarkLigPos format")

proc parseCursive*(bytes: openArray[uint8], off: int): CursiveSub =
  ## Parses cursive attachment.
  if off + 6 > bytes.len:
    raise newException(FontError, "short CursivePos table")
  let format = readU16(bytes, off)
  if format == 1u16:
    let covOff = int(readU16(bytes, off + 2))
    let cov = parseCoverage(bytes, off + covOff)
    let entryExitCount = int(readU16(bytes, off + 4))
    if off + 6 + entryExitCount * 4 > bytes.len:
      raise newException(FontError, "short CursivePos table")
    var entries = newSeq[Anchor](entryExitCount)
    var exits = newSeq[Anchor](entryExitCount)
    for i in 0 ..< entryExitCount:
      let entryOff = int(readU16(bytes, off + 6 + i * 4))
      let exitOff = int(readU16(bytes, off + 8 + i * 4))
      entries[i] = if entryOff == 0: Anchor(format: 0u16)
        else: parseAnchor(bytes, off + entryOff)
      exits[i] = if exitOff == 0: Anchor(format: 0u16)
        else: parseAnchor(bytes, off + exitOff)
    CursiveSub(coverage: cov, entryAnchors: entries, exitAnchors: exits)
  elif format == 2u16:
    if off + 9 > bytes.len:
      raise newException(FontError, "short CursivePos format 2")
    let covOff = readOffset32(bytes, off + 2)
    let cov =
      if covOff == 0: noCoverage()
      else: parseCoverage(bytes, off + covOff)
    let entryExitCount = int(readU24(bytes, off + 6))
    if off + 9 + entryExitCount * 6 > bytes.len:
      raise newException(FontError, "short CursivePos format 2")
    var entries = newSeq[Anchor](entryExitCount)
    var exits = newSeq[Anchor](entryExitCount)
    for i in 0 ..< entryExitCount:
      let entryOff = readOffset24(bytes, off + 9 + i * 6)
      let exitOff = readOffset24(bytes, off + 12 + i * 6)
      entries[i] = if entryOff == 0: Anchor(format: 0u16)
        else: parseAnchor(bytes, off + entryOff)
      exits[i] = if exitOff == 0: Anchor(format: 0u16)
        else: parseAnchor(bytes, off + exitOff)
    CursiveSub(coverage: cov, entryAnchors: entries, exitAnchors: exits)
  else:
    raise newException(FontError, "unsupported CursivePos format")

proc parsePosLookup(bytes: openArray[uint8], tableOff, off: int): PosLookup =
  # Parses one positioning lookup with extension flattening.
  let base = tableOff + off
  if base + 6 > bytes.len:
    raise newException(FontError, "short Lookup table")
  let lookupType = readU16(bytes, base)
  let flag = readU16(bytes, base + 2)
  let subCount = int(readU16(bytes, base + 4))
  if base + 6 + subCount * 2 + (if (flag and
      LookupUseMarkFilteringSet) != 0u16: 2 else: 0) > bytes.len:
    raise newException(FontError, "short Lookup table")
  var markSet = 0u16
  if (flag and LookupUseMarkFilteringSet) != 0u16:
    markSet = readU16(bytes, base + 6 + subCount * 2)
  var singles: seq[SinglePos] = @[]
  var pairs: seq[PairPos] = @[]
  var cursives: seq[CursiveSub] = @[]
  var markBases: seq[MarkSub] = @[]
  var markLigs: seq[LigSub] = @[]
  var markMarks: seq[MarkSub] = @[]
  var ctxs: seq[ContextSubst] = @[]
  var chains: seq[ChainContextSubst] = @[]
  var order: seq[PosLookupEntry] = @[]
  if lookupType == GposSinglePos:
    for i in 0 ..< subCount:
      let subOff = int(readU16(bytes, base + 6 + i * 2))
      try:
        singles.add(parseSinglePos(bytes, base + subOff))
        order.add((pkSingle, singles.len - 1))
      except FontError:
        continue
  elif lookupType == GposPairPos:
    for i in 0 ..< subCount:
      let subOff = int(readU16(bytes, base + 6 + i * 2))
      try:
        pairs.add(parsePairPos(bytes, base + subOff))
        order.add((pkPair, pairs.len - 1))
      except FontError:
        continue
  elif lookupType == GposCursivePos:
    for i in 0 ..< subCount:
      let subOff = int(readU16(bytes, base + 6 + i * 2))
      try:
        cursives.add(parseCursive(bytes, base + subOff))
        order.add((pkCursive, cursives.len - 1))
      except FontError:
        continue
  elif lookupType == GposMarkBasePos:
    for i in 0 ..< subCount:
      let subOff = int(readU16(bytes, base + 6 + i * 2))
      try:
        markBases.add(parseMarkBase(bytes, base + subOff))
        order.add((pkMarkBase, markBases.len - 1))
      except FontError:
        continue
  elif lookupType == GposMarkLigPos:
    for i in 0 ..< subCount:
      let subOff = int(readU16(bytes, base + 6 + i * 2))
      try:
        markLigs.add(parseMarkLig(bytes, base + subOff))
        order.add((pkMarkLig, markLigs.len - 1))
      except FontError:
        continue
  elif lookupType == GposMarkMarkPos:
    for i in 0 ..< subCount:
      let subOff = int(readU16(bytes, base + 6 + i * 2))
      try:
        markMarks.add(parseMarkMark(bytes, base + subOff))
        order.add((pkMarkMark, markMarks.len - 1))
      except FontError:
        continue
  elif lookupType == GposContextPos:
    for i in 0 ..< subCount:
      let subOff = int(readU16(bytes, base + 6 + i * 2))
      try:
        ctxs.add(parseContextSubst(bytes, base + subOff))
        order.add((pkContext, ctxs.len - 1))
      except FontError:
        # Skip unreadable or unsupported (wide) subtables.
        continue
  elif lookupType == GposChainedContextPos:
    for i in 0 ..< subCount:
      let subOff = int(readU16(bytes, base + 6 + i * 2))
      try:
        chains.add(parseChainContextSubst(bytes, base + subOff))
        order.add((pkChain, chains.len - 1))
      except FontError:
        continue
  elif lookupType == GposExtensionPos:
    for i in 0 ..< subCount:
      let subOff = int(readU16(bytes, base + 6 + i * 2))
      let extBase = base + subOff
      try:
        if extBase + 8 > bytes.len:
          raise newException(FontError, "short ExtensionPos table")
        if readU16(bytes, extBase) != 1u16:
          raise newException(FontError, "unsupported ExtensionPos format")
        let extType = readU16(bytes, extBase + 2)
        let extOffset = int(readU32(bytes, extBase + 4))
        if extOffset == 0 or extType == GposExtensionPos:
          continue
        let innerOff = extBase + extOffset
        case extType
        of GposSinglePos:
          singles.add(parseSinglePos(bytes, innerOff))
          order.add((pkSingle, singles.len - 1))
        of GposPairPos:
          pairs.add(parsePairPos(bytes, innerOff))
          order.add((pkPair, pairs.len - 1))
        of GposCursivePos:
          cursives.add(parseCursive(bytes, innerOff))
          order.add((pkCursive, cursives.len - 1))
        of GposMarkBasePos:
          markBases.add(parseMarkBase(bytes, innerOff))
          order.add((pkMarkBase, markBases.len - 1))
        of GposMarkLigPos:
          markLigs.add(parseMarkLig(bytes, innerOff))
          order.add((pkMarkLig, markLigs.len - 1))
        of GposMarkMarkPos:
          markMarks.add(parseMarkMark(bytes, innerOff))
          order.add((pkMarkMark, markMarks.len - 1))
        of GposContextPos:
          ctxs.add(parseContextSubst(bytes, innerOff))
          order.add((pkContext, ctxs.len - 1))
        of GposChainedContextPos:
          chains.add(parseChainContextSubst(bytes, innerOff))
          order.add((pkChain, chains.len - 1))
        else:
          continue
      except FontError:
        continue
  else:
    discard
  PosLookup(lookupType: lookupType, lookupFlag: flag,
    markFilteringSet: markSet, singlePos: singles, pairPos: pairs,
    cursivePos: cursives, markBasePos: markBases, markLigPos: markLigs,
    markMarkPos: markMarks, contextPos: ctxs, chainPos: chains,
    order: order)

proc emptyPosLookup*(): PosLookup =
  ## Placeholder for unreadable lookup slots.
  PosLookup(lookupType: 0u16, lookupFlag: 0u16, markFilteringSet: 0u16,
    singlePos: @[], pairPos: @[], cursivePos: @[], markBasePos: @[],
    markLigPos: @[], markMarkPos: @[], contextPos: @[], chainPos: @[],
    order: @[])

proc gposLookupCount*(gpos: GposData): int {.inline.} =
  ## Bounds for lookup indices: the full LookupList in both eager and
  ## lazy tables.
  if gpos.isNil:
    return 0
  max(gpos.table.lookups.len, gpos.table.slots.len)

type CoverageList = object
  # Coverages standing in for a lookup when building its filter.
  items: seq[Coverage]

iterator firstCoverages(list: CoverageList): lent Coverage =
  for c in list.items:
    yield c

proc peekMarkFilter(bytes: openArray[uint8], tableOff, off: int,
    filter: var InputFilter): bool =
  # Builds the filter of a mark attachment lookup from its mark coverages
  # alone, so a lookup that cannot match never parses its anchors. Reads
  # the same coverages the full parse would use, so the filter is never
  # narrower. False for any other lookup or anything unexpected.
  try:
    let base = tableOff + off
    if base < 0 or base + 6 > bytes.len:
      return false
    let lookupType = readU16(bytes, base)
    let subCount = int(readU16(bytes, base + 4))
    if base + 6 + subCount * 2 > bytes.len:
      return false
    var list = CoverageList()
    for i in 0 ..< subCount:
      var sub = base + int(readU16(bytes, base + 6 + i * 2))
      var kind = lookupType
      if kind == GposExtensionPos:
        if sub + 8 > bytes.len or readU16(bytes, sub) != 1u16:
          return false
        kind = readU16(bytes, sub + 2)
        let extOffset = int(readU32(bytes, sub + 4))
        if extOffset == 0:
          return false
        sub += extOffset
      if kind != GposMarkBasePos and kind != GposMarkLigPos and
          kind != GposMarkMarkPos:
        return false
      if sub + 4 > bytes.len or readU16(bytes, sub) != 1u16:
        return false
      list.items.add(parseCoverage(bytes, sub + int(readU16(bytes, sub + 2))))
    filter = buildInputFilter(list)
    true
  except FontError:
    false

proc parsedPosLookup(gpos: GposData, idx: int): ptr ParsedPosLookup =
  # Parses a deferred lookup body once; racing threads keep the first.
  gpos.data.sharedVar.slots[idx].parsed.getOrPublish:
    var lk =
      try:
        parsePosLookup(gpos.font.bytes, gpos.lookupBase, gpos.offsets[idx])
      except FontError:
        emptyPosLookup()
    let filter = buildInputFilter(lk)
    ParsedPosLookup(lookup: move(lk), filter: filter)

proc gposLookup*(gpos: GposData, idx: int): lent PosLookup =
  ## Borrows a lookup, parsing it on first use.
  if gpos.table.slots.len == 0:
    return gpos.table.lookups[idx]
  gpos.parsedPosLookup(idx).lookup

proc gposInputFilter*(gpos: GposData, idx: int): lent InputFilter =
  ## The first-glyph filter of a lookup, parsing as little as possible:
  ## mark attachment lookups read only their mark coverages, others parse
  ## through `gposLookup`. Accepts all for eagerly parsed tables. Fetch
  ## it again after `gposLookup`, which replaces a peeked filter.
  if idx < 0 or idx >= gpos.table.slots.len or idx >= gpos.offsets.len:
    return unfilteredInput
  template slot: untyped = gpos.data.sharedVar.slots[idx]
  let p = slot.parsed.peek()
  if p != nil:
    return p.filter
  let q = slot.peeked.peek()
  if q != nil:
    return q[]
  var filter = InputFilter()
  if peekMarkFilter(gpos.font.bytes, gpos.lookupBase, gpos.offsets[idx], filter):
    return slot.peeked.publish(filter)[]
  gpos.parsedPosLookup(idx).filter

proc getGposLookup*(gpos: GposData, idx: int): PosLookup {.inline.} =
  ## Returns an owned copy of the parsed lookup.
  gposLookup(gpos, idx)

proc parseGposTable*(bytes: openArray[uint8], off: int): GposData =
  ## Parses the full GPOS table eagerly.
  if off + 10 > bytes.len:
    raise newException(FontError, "short GPOS header")
  let scriptOff = int(readU16(bytes, off + 4))
  let featureOff = int(readU16(bytes, off + 6))
  let lookupOff = int(readU16(bytes, off + 8))
  let scripts = parseScriptList(bytes, off + scriptOff)
  let features = parseFeatureList(bytes, off + featureOff)
  var lookups: seq[PosLookup] = @[]
  let lookupBase = off + lookupOff
  let lookupCount = int(readU16(bytes, lookupBase))
  if lookupBase + 2 + lookupCount * 2 > bytes.len:
    raise newException(FontError, "short LookupList")
  for i in 0 ..< lookupCount:
    let loff = int(readU16(bytes, lookupBase + 2 + i * 2))
    try:
      lookups.add(parsePosLookup(bytes, lookupBase, loff))
    except FontError:
      lookups.add(emptyPosLookup())
  initGposData(scripts, features, lookups)

proc parseGpos*(f: SfntFont): Option[GposData] =
  ## Parses scripts and features eagerly, defers lookup bodies until
  ## first use via `getGposLookup`.
  let (ok, off, len) = f.tableData(TagGpos)
  if not ok or len < 10:
    return none(GposData)
  try:
    let bytes {.cursor.} = f.bytes
    if off + 10 > bytes.len:
      raise newException(FontError, "short GPOS header")
    let scripts = parseScriptList(bytes, off + int(readU16(bytes, off + 4)))
    let features = parseFeatureList(bytes, off + int(readU16(bytes, off + 6)))
    let lookupBase = off + int(readU16(bytes, off + 8))
    let lookupCount = int(readU16(bytes, lookupBase))
    if lookupBase + 2 + lookupCount * 2 > bytes.len:
      raise newException(FontError, "short LookupList")
    var offsets = newSeq[int](lookupCount)
    for i in 0 ..< lookupCount:
      offsets[i] = int(readU16(bytes, lookupBase + 2 + i * 2))
    some(GposData(data: box(GposTable(scripts: scripts, features: features,
      font: f, lookupBase: lookupBase, offsets: offsets,
      slots: newSeq[PosLookupSlot](lookupCount)))))
  except FontError:
    none(GposData)
