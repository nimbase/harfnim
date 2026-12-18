import std/[atomics, options]

import ./buildmode
import ./oncecell
import ./buffer
import ./draw
import ./glyf
import ./gvar
import ./varstore
import ./cff

type
  FontError* = object of CatchableError

  TableEntry* = object ## Font table directory entry.
    tag*: uint32
    ## Table tag.
    offset*: int
    ## Byte offset of the table.
    length*: int ## Byte length of the table.

  NameEntry* = object ## Name table record.
    platformID*: uint16
    ## Platform id.
    encodingID*: uint16
    ## Encoding id.
    languageID*: uint16
    ## Language id.
    nameID*: uint16
    ## Name id.
    bytes*: seq[uint8] ## Raw name bytes.

  FvarAxis* = object ## Variable font axis.
    tag*: uint32
    ## Axis tag.
    min*: float32
    ## Minimum user value.
    default*: float32
    ## Default user value.
    max*: float32
    ## Maximum user value.
    hidden*: bool
    ## True when the axis is hidden.
    nameID*: uint16 ## Name table id.

  AvarSegment* = tuple[fromV, toV: float32] ## Avar remapping segment.

  CmapFast = object
    # The selected cmap subtable, validated once at parse time so lookups
    # read inside known bounds and never raise.
    offset: int
    format: uint16
    count: int
    first: uint32
    limit: int # Bytes the validated reads may touch.

  LocaTable = object # `loca` offsets, parsed on first use.
    ok: bool
    starts: seq[int]
    ends: seq[int]

  FaceData = object
    # Parsed once and never changed, except the atomic caches at the end.
    bytes: seq[uint8]
    tables: seq[TableEntry]
    unitsPerEm: uint16
    numGlyphs: uint16
    numHMetrics: uint16
    locaFormat: int16
    hasVMetrics: bool
    numVMetrics: uint16
    isSymbol: bool
    cmapOffset: int
    cmap14Offset: int
    names: seq[NameEntry]
    fvarAxes: seq[FvarAxis]
    avarMaps: seq[seq[AvarSegment]]
    hvarStore: VarStore
    hvarAdvMap: DeltaSetIndexMap
    vvarStore: VarStore
    vvarAdvMap: DeltaSetIndexMap
    mvarStore: VarStore
    mvarRecords: seq[MvarRecord]
    gdefVarStore: VarStore
    cmapFast: CmapFast
    hmtxOffset, hmtxLen: int
    gvarHeader: Option[GvarTable]
    # Location-independent gvar metadata. The face owns the variation bytes.
    cmapCache: array[256, Atomic[uint64]]
    # Direct-mapped `mapUnicode` results: (codepoint + 1) shl 32 or gid;
    # zero marks an empty slot. One word holds a whole entry, so threads
    # read and write entries with relaxed atomics and never see a torn one.
    loca: OnceCell[LocaTable]

  SfntFont* = object
    ## Parsed font handle. Copies are O(1) and share the font bytes and
    ## parsed tables through an atomically counted `Box`, so a copy can be
    ## sent to another thread and used there. The parsed data never changes;
    ## the lazily filled caches inside it publish with atomics.
    data: Box[FaceData]

template face(f: SfntFont): lent FaceData =
  f.data.unsafeGet()

proc isNil*(f: SfntFont): bool {.inline.} =
  ## True for a default `SfntFont` that holds no parsed font.
  f.data.isEmpty

proc `==`*(a, b: SfntFont): bool {.inline.} =
  ## True when both handles share one parsed font.
  sameBox(a.data, b.data)

proc bytes*(f: SfntFont): lent seq[uint8] {.inline.} =
  ## Raw font bytes, shared by every copy of the handle.
  f.face.bytes

proc tables*(f: SfntFont): lent seq[TableEntry] {.inline.} =
  ## Table directory entries.
  f.face.tables

proc unitsPerEm*(f: SfntFont): uint16 {.inline.} =
  ## Design units per em.
  f.face.unitsPerEm

proc numGlyphs*(f: SfntFont): uint16 {.inline.} =
  ## Glyph count.
  f.face.numGlyphs

proc numHMetrics*(f: SfntFont): uint16 {.inline.} =
  ## Horizontal metric count.
  f.face.numHMetrics

proc locaFormat*(f: SfntFont): int16 {.inline.} =
  ## Short or long loca offsets.
  f.face.locaFormat

proc hasVMetrics*(f: SfntFont): bool {.inline.} =
  ## True when vertical metrics exist.
  f.face.hasVMetrics

proc numVMetrics*(f: SfntFont): uint16 {.inline.} =
  ## Vertical metric count.
  f.face.numVMetrics

proc isSymbol*(f: SfntFont): bool {.inline.} =
  ## True for symbol encoded fonts.
  f.face.isSymbol

proc cmapOffset*(f: SfntFont): int {.inline.} =
  ## Selected cmap subtable offset, or -1.
  f.face.cmapOffset

proc cmap14Offset*(f: SfntFont): int {.inline.} =
  ## Format 14 subtable offset, or -1.
  f.face.cmap14Offset

proc names*(f: SfntFont): lent seq[NameEntry] {.inline.} =
  ## Name records.
  f.face.names

proc fvarAxes*(f: SfntFont): lent seq[FvarAxis] {.inline.} =
  ## Variation axes.
  f.face.fvarAxes

proc avarMaps*(f: SfntFont): lent seq[seq[AvarSegment]] {.inline.} =
  ## Per-axis avar maps.
  f.face.avarMaps

proc hvarStore*(f: SfntFont): lent VarStore {.inline.} =
  ## Horizontal advance variation store.
  f.face.hvarStore

proc hvarAdvMap*(f: SfntFont): lent DeltaSetIndexMap {.inline.} =
  ## Horizontal advance index map.
  f.face.hvarAdvMap

proc vvarStore*(f: SfntFont): lent VarStore {.inline.} =
  ## Vertical advance variation store.
  f.face.vvarStore

proc vvarAdvMap*(f: SfntFont): lent DeltaSetIndexMap {.inline.} =
  ## Vertical advance index map.
  f.face.vvarAdvMap

proc mvarStore*(f: SfntFont): lent VarStore {.inline.} =
  ## Metrics variation store.
  f.face.mvarStore

proc mvarRecords*(f: SfntFont): lent seq[MvarRecord] {.inline.} =
  ## Metrics value records (tag plus delta-set indexes).
  f.face.mvarRecords

proc gdefVarStore*(f: SfntFont): lent VarStore {.inline.} =
  ## GDEF item variation store.
  f.face.gdefVarStore

proc tagOf(a, b, c, d: char): uint32 {.inline.} =
  # Builds a tag from four characters.
  (uint32(uint8(a)) shl 24) or (uint32(uint8(b)) shl 16) or (uint32(uint8(c)) shl 8) or
    uint32(uint8(d))

const
  TagHead = 0x68656164u32
  TagHhea = 0x68686561u32
  TagMaxp = 0x6D617870u32
  TagHmtx = 0x686D7478u32
  TagCmap = 0x636D6170u32
  TagLoca = 0x6C6F6361u32
  TagGlyf = 0x676C7966u32
  TagVhea = 0x76686561u32
  TagVmtx = 0x766D7478u32
  TagOs2 = 0x4F532F32u32
  TagCff = 0x43464620u32
  TagCff2 = 0x43464632u32
  TagName = 0x6E616D65u32
  TagFvar = 0x66766172u32
  TagAvar = 0x61766172u32
  TagGvar = 0x67766172u32
  TagHvar = 0x48564152u32
  TagVvar = 0x56564152u32
  TagMvar = 0x4D564152u32
  TagGdef = 0x47444546u32

proc checkBounds(bytes: openArray[uint8], off, size: int) {.inline.} =
  # Raises FontError when the range leaves the buffer.
  if off < 0 or off > bytes.len or size < 0 or size > bytes.len - off:
    raise newException(FontError, "font data out of bounds")

proc readU16*(bytes: openArray[uint8], off: int): uint16 {.inline.} =
  ## Reads a big endian uint16 with bounds checking.
  checkBounds(bytes, off, 2)
  (uint16(bytes[off]) shl 8) or uint16(bytes[off + 1])

{.push boundChecks: off.}
proc readU16Fast(bytes: openArray[uint8], off: int): uint16 {.inline.} =
  # Unchecked read for offsets the caller has already validated.
  (uint16(bytes[off]) shl 8) or uint16(bytes[off + 1])

{.pop.}

proc readI16*(bytes: openArray[uint8], off: int): int16 {.inline.} =
  ## Reads a big endian int16 with bounds checking.
  cast[int16](readU16(bytes, off))

proc readU32*(bytes: openArray[uint8], off: int): uint32 {.inline.} =
  ## Reads a big endian uint32 with bounds checking.
  checkBounds(bytes, off, 4)
  (uint32(bytes[off]) shl 24) or (uint32(bytes[off + 1]) shl 16) or
    (uint32(bytes[off + 2]) shl 8) or uint32(bytes[off + 3])

proc readU24*(bytes: openArray[uint8], off: int): uint32 {.inline.} =
  ## Reads a big endian uint24 with bounds checking.
  checkBounds(bytes, off, 3)
  (uint32(bytes[off]) shl 16) or (uint32(bytes[off + 1]) shl 8) or uint32(
    bytes[off + 2]
  )

proc readI24*(bytes: openArray[uint8], off: int): int32 =
  ## Reads a big endian int24 with sign extension.
  let u = readU24(bytes, off)
  if (u and 0x800000u32) != 0u32:
    int32(u or 0xFF000000u32)
  else:
    int32(u)

proc readOffset24*(bytes: openArray[uint8], off: int): int {.inline.} =
  ## Reads a 24 bit offset as an int.
  int(readU24(bytes, off))

proc readOffset32*(bytes: openArray[uint8], off: int): int {.inline.} =
  ## Reads a 32 bit offset as an int.
  int(readU32(bytes, off))

proc u16be(bytes: seq[uint8], off: int): uint16 {.used.} =
  # Legacy big endian uint16 reader.
  readU16(bytes, off)

proc i16be(bytes: seq[uint8], off: int): int16 {.used.} =
  # Legacy big endian int16 reader.
  readI16(bytes, off)

proc u24be(bytes: seq[uint8], off: int): uint32 {.used.} =
  # Legacy big endian uint24 reader.
  checkBounds(bytes, off, 3)
  (uint32(bytes[off]) shl 16) or (uint32(bytes[off + 1]) shl 8) or uint32(
    bytes[off + 2]
  )

proc u32be(bytes: seq[uint8], off: int): uint32 {.used.} =
  # Legacy big endian uint32 reader.
  readU32(bytes, off)

proc findTable(tables: openArray[TableEntry], tag: uint32): int =
  # Finds a table index, -1 when absent.
  for i, t in tables:
    if t.tag == tag:
      return i
  -1

proc tableData(
    tables: openArray[TableEntry], tag: uint32
): tuple[ok: bool, offset, len: int] =
  let i = tables.findTable(tag)
  if i < 0:
    (false, 0, 0)
  else:
    (true, tables[i].offset, tables[i].length)

proc hasTable*(f: SfntFont, tag: uint32): bool {.inline.} =
  ## True when the font holds the table.
  f.tables.findTable(tag) >= 0

proc tableData*(f: SfntFont, tag: uint32): tuple[ok: bool, offset, len: int] =
  ## Returns table offset and length, reporting absence.
  f.tables.tableData(tag)

proc parseCmapSelection(
    bytes: seq[uint8], cmapOff, cmapLen: int
): tuple[subtable: int, isSymbol: bool] =
  # Picks the best cmap subtable by platform preference.
  let numTables = int(u16be(bytes, cmapOff + 2))
  if numTables > (cmapLen - 4) div 8:
    return (-1, false)
  type Rec = tuple[plat, enc: uint16, off: int]
  var recs: seq[Rec] = @[]
  for i in 0 ..< numTables:
    let base = cmapOff + 4 + i * 8
    let relative = u32be(bytes, base + 4)
    if uint64(relative) <= uint64(cmapLen - 2):
      recs.add((u16be(bytes, base), u16be(bytes, base + 2), cmapOff + int(relative)))
  # Prefer full-repertoire records, then BMP and older Unicode encodings.
  # Platform 0 encoding 5 is a variation supplement, handled separately.
  const pref: array[9, tuple[p, e: uint16]] = [
    (3u16, 10u16),
    (0u16, 6u16),
    (0u16, 4u16),
    (3u16, 1u16),
    (0u16, 3u16),
    (0u16, 2u16),
    (0u16, 1u16),
    (0u16, 0u16),
    (3u16, 0u16),
  ]
  for (p, e) in pref:
    for r in recs:
      if r.plat == p and r.enc == e:
        return (r.off, p == 3u16 and e == 0u16)
  (-1, false)

proc findCmap14Offset(bytes: seq[uint8], cmapOff, cmapLen: int): int =
  ## Absolute offset of the first format 14 (UVS) subtable, or -1.
  ## Malformed entries are skipped; never raises beyond the caller's
  ## bounds checking.
  let numTables = int(readU16(bytes, cmapOff + 2))
  if numTables > (cmapLen - 4) div 8:
    return -1
  for i in 0 ..< numTables:
    let base = cmapOff + 4 + i * 8
    let relative = readU32(bytes, base + 4)
    if uint64(relative) <= uint64(cmapLen - 10):
      let sub = cmapOff + int(relative)
      if readU16(bytes, sub) == 14u16:
        let length = readU32(bytes, sub + 2)
        if length >= 10 and uint64(length) <= uint64(cmapLen - int(relative)):
          return sub
  -1

proc readU24At(bytes: seq[uint8], off: int): uint32 {.inline.} =
  # Reads an unchecked big endian uint24.
  (uint32(bytes[off]) shl 16) or (uint32(bytes[off + 1]) shl 8) or uint32(
    bytes[off + 2]
  )

proc cmap14VariantUncached(
    bytes: seq[uint8],
    sub: int,
    base, selector: uint32,
    numGlyphs: uint16,
    nominal: Option[uint32],
): Option[uint32] =
  ## Resolves one (base, selector) pair through a format 14 subtable.
  ## Non-default mappings win; default ranges fall back to the nominal
  ## glyph. Malformed data yields none (contained, like other cmap
  ## lookups) rather than raising.
  if sub < 0 or bytes.len - sub < 10:
    return none(uint32)
  if readU16(bytes, sub) != 14u16:
    return none(uint32)
  let length = readU32(bytes, sub + 2)
  if length < 10 or uint64(length) > uint64(bytes.len - sub):
    return none(uint32)
  let endOffset = sub + int(length)
  let recordCount = readU32(bytes, sub + 6)
  if uint64(recordCount) > uint64((int(length) - 10) div 11):
    return none(uint32)
  # Records are sorted by selector; binary search them.
  var lo = 0
  var hi = int(recordCount)
  var found = -1
  while lo < hi:
    let mid = lo + ((hi - lo) shr 1)
    let sel = readU24At(bytes, sub + 10 + mid * 11)
    if sel < selector:
      lo = mid + 1
    elif sel > selector:
      hi = mid
    else:
      found = mid
      break
  if found < 0:
    return none(uint32)
  let recOff = sub + 10 + found * 11
  let defaultOff = readU32(bytes, recOff + 3)
  let nonDefaultOff = readU32(bytes, recOff + 7)
  if nonDefaultOff > 0 and nonDefaultOff <= length - 4:
    let t = sub + int(nonDefaultOff)
    let numMappings = readU32(bytes, t)
    if uint64(numMappings) <= uint64((endOffset - t - 4) div 5):
      var first = 0
      var past = int(numMappings)
      while first < past:
        let mid = first + ((past - first) shr 1)
        let entry = t + 4 + mid * 5
        let u = readU24At(bytes, entry)
        if u < base:
          first = mid + 1
        elif u > base:
          past = mid
        else:
          let gid = readU16(bytes, entry + 3)
          if gid == 0u16 or gid >= numGlyphs:
            return none(uint32)
          return some(uint32(gid))
  if defaultOff > 0 and defaultOff <= length - 4:
    let t = sub + int(defaultOff)
    let numRanges = readU32(bytes, t)
    if uint64(numRanges) <= uint64((endOffset - t - 4) div 4):
      var first = 0
      var past = int(numRanges)
      while first < past:
        let mid = first + ((past - first) shr 1)
        let entry = t + 4 + mid * 4
        let s = readU24At(bytes, entry)
        let e = s + uint32(bytes[entry + 3])
        if base < s:
          past = mid
        elif base > e:
          first = mid + 1
        else:
          return nominal
  none(uint32)

proc parseNameRecords(bytes: seq[uint8], tableOff, tableLen: int): seq[NameEntry] =
  ## Parses the `name` table directory; formats share one record layout
  ## and malformed tables yield an empty list (contained).
  result = @[]
  if tableOff < 0 or tableLen < 6 or tableOff + tableLen > bytes.len:
    return
  let format = readU16(bytes, tableOff)
  if format > 1u16:
    return
  let count = int(readU16(bytes, tableOff + 2))
  let stringOffset = int(readU16(bytes, tableOff + 4))
  if stringOffset < 0 or stringOffset > tableLen:
    return
  if tableOff + 6 + count * 12 > tableOff + tableLen:
    return
  if tableOff + 6 + count * 12 > bytes.len:
    return
  let storage = tableOff + stringOffset
  for i in 0 ..< count:
    let base = tableOff + 6 + i * 12
    let length = int(readU16(bytes, base + 8))
    let strOff = int(readU16(bytes, base + 10))
    if strOff < 0 or length < 0 or strOff + length > tableLen - stringOffset:
      continue
    if storage + strOff + length > bytes.len:
      continue
    var raw = newSeq[uint8](length)
    for k in 0 ..< length:
      raw[k] = bytes[storage + strOff + k]
    result.add(
      NameEntry(
        platformID: readU16(bytes, base),
        encodingID: readU16(bytes, base + 2),
        languageID: readU16(bytes, base + 4),
        nameID: readU16(bytes, base + 6),
        bytes: raw,
      )
    )

proc decodeNameUtf16Be(raw: seq[uint8]): string =
  # Decodes UTF-16BE as UTF-8 with replacement characters.
  result = ""
  var i = 0
  while i + 1 < raw.len:
    let u = (uint32(raw[i]) shl 8) or uint32(raw[i + 1])
    i += 2
    var cp = u
    if cp >= 0xD800u32 and cp <= 0xDBFFu32 and i + 1 < raw.len:
      let lo = (uint32(raw[i]) shl 8) or uint32(raw[i + 1])
      if lo >= 0xDC00u32 and lo <= 0xDFFFu32:
        cp = 0x10000u32 + ((cp - 0xD800u32) shl 10) + (lo - 0xDC00u32)
        i += 2
    if cp < 0x80u32:
      result.add(char(cp))
    elif cp < 0x800u32:
      result.add(char(0xC0u32 or (cp shr 6)))
      result.add(char(0x80u32 or (cp and 0x3Fu32)))
    elif cp < 0x10000u32:
      result.add(char(0xE0u32 or (cp shr 12)))
      result.add(char(0x80u32 or ((cp shr 6) and 0x3Fu32)))
      result.add(char(0x80u32 or (cp and 0x3Fu32)))
    elif cp <= 0x10FFFFu32:
      result.add(char(0xF0u32 or (cp shr 18)))
      result.add(char(0x80u32 or ((cp shr 12) and 0x3Fu32)))
      result.add(char(0x80u32 or ((cp shr 6) and 0x3Fu32)))
      result.add(char(0x80u32 or (cp and 0x3Fu32)))
    else:
      result.add("\xEF\xBF\xBD")

proc decodeNameBytes*(e: NameEntry): string =
  ## Decodes a name record to UTF-8; other platforms use Latin-1.
  if e.platformID == 0u16 or e.platformID == 3u16:
    result = decodeNameUtf16Be(e.bytes)
  else:
    result = ""
    for b in e.bytes:
      let cp = uint32(b)
      if cp < 0x80u32:
        result.add(char(cp))
      else:
        result.add(char(0xC0u32 or (cp shr 6)))
        result.add(char(0x80u32 or (cp and 0x3Fu32)))

proc fixedToFloat*(v: int32): float32 {.inline.} =
  ## Converts 16.16 fixed point to float.
  float32(v) / 65536.0f32

proc f2dot14ToFloat*(v: int16): float32 {.inline.} =
  ## Converts 2.14 fixed point to float.
  float32(v) / 16384.0f32

proc parseFvarAxes*(bytes: seq[uint8], tableOff, tableLen: int): seq[FvarAxis] =
  ## Parses `fvar` axes, skipping instances; malformed yields empty.
  result = @[]
  if tableOff < 0 or tableLen < 16 or tableOff + tableLen > bytes.len:
    return
  if readU32(bytes, tableOff) != 0x00010000u32:
    return
  let axesOff = int(readU16(bytes, tableOff + 4))
  let axisCount = int(readU16(bytes, tableOff + 8))
  let axisSize = int(readU16(bytes, tableOff + 10))
  let instanceCount = int(readU16(bytes, tableOff + 12))
  let instanceSize = int(readU16(bytes, tableOff + 14))
  if axisCount < 0 or axisSize < 20 or instanceCount < 0 or instanceSize < 0:
    return
  if axesOff < 0 or axesOff + axisCount * axisSize > tableLen:
    return
  for i in 0 ..< axisCount:
    let base = tableOff + axesOff + i * axisSize
    if base + 20 > tableOff + tableLen or base + 20 > bytes.len:
      return @[]
    result.add(
      FvarAxis(
        tag: readU32(bytes, base),
        min: fixedToFloat(cast[int32](readU32(bytes, base + 4))),
        default: fixedToFloat(cast[int32](readU32(bytes, base + 8))),
        max: fixedToFloat(cast[int32](readU32(bytes, base + 12))),
        hidden: (readU16(bytes, base + 16) and 0x0001u16) != 0u16,
        nameID: readU16(bytes, base + 18),
      )
    )

proc parseAvarMaps*(
    bytes: seq[uint8], tableOff, tableLen, axisCount: int
): seq[seq[AvarSegment]] =
  ## Parses `avar` maps per axis; missing maps are identity.
  result = newSeq[seq[AvarSegment]](max(axisCount, 0))
  if tableOff < 0 or tableLen < 8 or tableOff + tableLen > bytes.len:
    return
  if readU32(bytes, tableOff) != 0x00010000u32:
    return
  if readU16(bytes, tableOff + 4) != 0u16:
    return
  let tableAxes = int(readU16(bytes, tableOff + 6))
  if tableAxes < 0:
    return
  var pos = tableOff + 8
  for a in 0 ..< min(tableAxes, axisCount):
    if pos + 2 > tableOff + tableLen or pos + 2 > bytes.len:
      return
    let segCount = int(readU16(bytes, pos))
    pos += 2
    if segCount < 0 or pos + segCount * 4 > tableOff + tableLen or
        pos + segCount * 4 > bytes.len:
      return
    for _ in 0 ..< segCount:
      let fromV = f2dot14ToFloat(cast[int16](readU16(bytes, pos)))
      let toV = f2dot14ToFloat(cast[int16](readU16(bytes, pos + 2)))
      result[a].add((fromV, toV))
      pos += 4

proc normalizeAxisValue*(axis: FvarAxis, userValue: float32): float32 =
  ## Maps a user-space axis value to [-1, 1] per the OT spec, guarding
  ## degenerate ranges (min == default or max == default).
  if userValue < axis.default:
    if axis.default == axis.min:
      return 0.0f32
    result = (userValue - axis.default) / (axis.default - axis.min)
  elif userValue > axis.default:
    if axis.max == axis.default:
      return 0.0f32
    result = (userValue - axis.default) / (axis.max - axis.default)
  else:
    return 0.0f32
  if result < -1.0f32:
    return -1.0f32
  elif result > 1.0f32:
    return 1.0f32
  else:
    return result

proc applyAvarMap*(segments: seq[AvarSegment], v: float32): float32 =
  ## Piecewise-linear avar remap of a normalized coordinate. Empty maps
  ## are identity; inputs outside the map clamp to its endpoints.
  if segments.len == 0:
    return v
  if v <= segments[0].fromV:
    return segments[0].toV
  for i in 1 ..< segments.len:
    if v <= segments[i].fromV:
      let (f0, t0) = segments[i - 1]
      let (f1, t1) = segments[i]
      if f1 == f0:
        return t1
      let t = (v - f0) / (f1 - f0)
      return t0 + t * (t1 - t0)
  segments[^1].toV

proc prepareCmapFast(bytes: openArray[uint8], off, tableEnd: int): CmapFast =
  # A negative limit indicates an unusable subtable at this offset.
  result.offset = off
  result.limit = -1
  if off < 0 or tableEnd - off < 4:
    return
  let format = readU16(bytes, off)
  let length =
    case format
    of 0u16, 4u16, 6u16:
      uint32(readU16(bytes, off + 2))
    of 10u16, 12u16, 13u16:
      if tableEnd - off < 8:
        return
      readU32(bytes, off + 4)
    else:
      return
  if uint64(length) > uint64(tableEnd - off):
    return
  let size = int(length)
  let limit = off + size
  case format
  of 0u16:
    if size >= 262:
      result = CmapFast(offset: off, format: format, limit: limit)
  of 4u16:
    if size < 16:
      return
    let segCount = int(readU16(bytes, off + 6)) div 2
    if segCount > 0 and segCount <= (size - 16) div 8:
      result = CmapFast(offset: off, format: format, count: segCount, limit: limit)
  of 6u16:
    if size < 10:
      return
    let first = uint32(readU16(bytes, off + 6))
    let count = int(readU16(bytes, off + 8))
    if count <= (size - 10) div 2:
      result =
        CmapFast(offset: off, format: format, count: count, first: first, limit: limit)
  of 10u16:
    if size < 20:
      return
    let first = readU32(bytes, off + 12)
    let count = readU32(bytes, off + 16)
    if uint64(count) <= uint64((size - 20) div 2):
      result = CmapFast(
        offset: off, format: format, count: int(count), first: first, limit: limit
      )
  of 12u16, 13u16:
    if size < 16:
      return
    let count = readU32(bytes, off + 12)
    if uint64(count) <= uint64((size - 16) div 12):
      result = CmapFast(offset: off, format: format, count: int(count), limit: limit)
  else:
    discard

{.push boundChecks: off, overflowChecks: off, rangeChecks: off.}
# Hot lookups: every read below stays inside ranges validated by
# `prepareCmapFast` or checked explicitly, so they never raise.

template be16(bytes: openArray[uint8], off: int): uint16 =
  (uint16(bytes[off]) shl 8) or uint16(bytes[off + 1])

template be32(bytes: openArray[uint8], off: int): uint32 =
  (uint32(bytes[off]) shl 24) or (uint32(bytes[off + 1]) shl 16) or
    (uint32(bytes[off + 2]) shl 8) or uint32(bytes[off + 3])

proc cmapFastLookup(bytes: openArray[uint8], cm: CmapFast, cp: uint32): uint32 =
  # Maps through the validated subtable; 0 when unmapped.
  let off = cm.offset
  case cm.format
  of 0u16:
    if cp > 0xFFu32:
      0u32
    else:
      uint32(bytes[off + 6 + int(cp)])
  of 4u16:
    if cp > 0xFFFFu32:
      return 0u32
    let segCount = cm.count
    let endBase = off + 14
    var lo = 0
    var hi = segCount
    while lo < hi:
      let mid = (lo + hi) shr 1
      if uint32(be16(bytes, endBase + mid * 2)) < cp:
        lo = mid + 1
      else:
        hi = mid
    if lo >= segCount:
      return 0u32
    let seg = lo
    let startBase = endBase + segCount * 2 + 2
    let start = uint32(be16(bytes, startBase + seg * 2))
    if cp < start:
      return 0u32
    let delta = uint32(be16(bytes, startBase + segCount * 2 + seg * 2))
    let rangeBase = startBase + segCount * 4
    let rangeOff = int(be16(bytes, rangeBase + seg * 2))
    if rangeOff == 0:
      return (cp + delta) and 0xFFFFu32
    let p = rangeBase + seg * 2
    let relative = rangeOff + int(cp - start) * 2
    if relative > cm.limit - p - 2:
      return 0u32
    let raw = uint32(be16(bytes, p + relative))
    if raw == 0u32:
      0u32
    else:
      (raw + delta) and 0xFFFFu32
  of 6u16, 10u16:
    if cp < cm.first or cp - cm.first >= uint32(cm.count):
      return 0u32
    let base = off + (if cm.format == 6u16: 10 else: 20)
    uint32(be16(bytes, base + int(cp - cm.first) * 2))
  of 12u16, 13u16:
    var lo = 0
    var hi = cm.count
    while lo < hi:
      let mid = lo + ((hi - lo) shr 1)
      let base = off + 16 + mid * 12
      if cp < be32(bytes, base):
        hi = mid
      elif cp > be32(bytes, base + 4):
        lo = mid + 1
      else:
        let glyph = be32(bytes, base + 8)
        return
          if cm.format == 12u16:
            glyph + (cp - be32(bytes, base))
          else:
            glyph
    0u32
  else:
    0u32

{.pop.}

proc parseFontData(bytes: sink seq[uint8], faceIndex: int): SfntFont =
  # Parses one face from raw bytes, handling TTC collections.
  if bytes.len < 12:
    raise newException(FontError, "font too small for offset table")
  let magic = u32be(bytes, 0)
  var fontOff = 0
  if magic == 0x74746366u32:
    let numFonts = u32be(bytes, 8)
    if faceIndex < 0 or uint64(faceIndex) >= uint64(numFonts) or
        faceIndex >= (bytes.len - 12) div 4:
      raise newException(FontError, "face index out of range")
    let offset = u32be(bytes, 12 + faceIndex * 4)
    if uint64(offset) > uint64(bytes.len - 12):
      raise newException(FontError, "font offset out of bounds")
    fontOff = int(offset)
  elif magic notin [0x00010000u32, 0x4F54544Fu32, 0x74727565u32, 0x74797031u32]:
    raise newException(FontError, "not a TrueType/OpenType font")
  let numTables = int(u16be(bytes, fontOff + 4))
  if numTables > (bytes.len - fontOff - 12) div 16:
    raise newException(FontError, "font too small for table directory")
  var tables: seq[TableEntry] = @[]
  for i in 0 ..< numTables:
    let base = fontOff + 12 + i * 16
    let tag = u32be(bytes, base)
    # Table offsets are from the start of the file, even inside a TTC.
    let off = u32be(bytes, base + 8)
    let len = u32be(bytes, base + 12)
    if uint64(off) + uint64(len) > uint64(bytes.len):
      raise newException(FontError, "table out of bounds")
    tables.add(TableEntry(tag: tag, offset: int(off), length: int(len)))
  var d: FaceData
  d.tables = tables
  d.cmapOffset = -1
  let head = d.tables.tableData(TagHead)
  if not head.ok or head.len < 54:
    raise newException(FontError, "missing or short head table")
  d.unitsPerEm = u16be(bytes, head.offset + 18)
  d.locaFormat = i16be(bytes, head.offset + 50)
  let maxp = d.tables.tableData(TagMaxp)
  if not maxp.ok or maxp.len < 6:
    raise newException(FontError, "missing or short maxp table")
  d.numGlyphs = u16be(bytes, maxp.offset + 4)
  let hhea = d.tables.tableData(TagHhea)
  if not hhea.ok or hhea.len < 36:
    raise newException(FontError, "missing or short hhea table")
  d.numHMetrics = u16be(bytes, hhea.offset + 34)
  let hmtx = d.tables.tableData(TagHmtx)
  if hmtx.ok:
    d.hmtxOffset = hmtx.offset
    d.hmtxLen = hmtx.len
  let vhea = d.tables.tableData(TagVhea)
  if vhea.ok and vhea.len >= 36:
    d.hasVMetrics = true
    d.numVMetrics = u16be(bytes, vhea.offset + 34)
  let cmap = d.tables.tableData(TagCmap)
  if cmap.ok and cmap.len >= 4:
    let (sub, sym) = parseCmapSelection(bytes, cmap.offset, cmap.len)
    d.cmapOffset = sub
    d.isSymbol = sym
    d.cmapFast = prepareCmapFast(bytes, sub, cmap.offset + cmap.len)
    d.cmap14Offset = findCmap14Offset(bytes, cmap.offset, cmap.len)
  else:
    d.cmap14Offset = -1
  let name = d.tables.tableData(TagName)
  if name.ok:
    d.names = parseNameRecords(bytes, name.offset, name.len)
  else:
    d.names = @[]
  let fvar = d.tables.tableData(TagFvar)
  if fvar.ok:
    d.fvarAxes = parseFvarAxes(bytes, fvar.offset, fvar.len)
  else:
    d.fvarAxes = @[]
  let avar = d.tables.tableData(TagAvar)
  if avar.ok and d.fvarAxes.len > 0:
    d.avarMaps = parseAvarMaps(bytes, avar.offset, avar.len, d.fvarAxes.len)
  else:
    d.avarMaps = newSeq[seq[AvarSegment]](d.fvarAxes.len)
  let hvar = d.tables.tableData(TagHvar)
  if hvar.ok and hvar.len >= 20 and readU16(bytes, hvar.offset) == 1u16:
    let storeOff = int(readU32(bytes, hvar.offset + 4))
    let advOff = int(readU32(bytes, hvar.offset + 8))
    if storeOff != 0:
      d.hvarStore =
        parseItemVariationStore(bytes, hvar.offset + storeOff, hvar.len - storeOff)
    if advOff != 0 and d.hvarStore.ok:
      d.hvarAdvMap =
        parseDeltaSetIndexMap(bytes, hvar.offset + advOff, hvar.len - advOff)
  let vvar = d.tables.tableData(TagVvar)
  if vvar.ok and vvar.len >= 20 and readU16(bytes, vvar.offset) == 1u16:
    let storeOff = int(readU32(bytes, vvar.offset + 4))
    let advOff = int(readU32(bytes, vvar.offset + 8))
    if storeOff != 0:
      d.vvarStore =
        parseItemVariationStore(bytes, vvar.offset + storeOff, vvar.len - storeOff)
    if advOff != 0 and d.vvarStore.ok:
      d.vvarAdvMap =
        parseDeltaSetIndexMap(bytes, vvar.offset + advOff, vvar.len - advOff)
  let mvar = d.tables.tableData(TagMvar)
  if mvar.ok and mvar.len >= 14 and readU16(bytes, mvar.offset) == 1u16:
    let recSize = int(readU16(bytes, mvar.offset + 6))
    let recCount = int(readU16(bytes, mvar.offset + 8))
    let storeOff = int(readU32(bytes, mvar.offset + 10))
    let recBase = mvar.offset + 14
    if recSize >= 8 and recCount >= 0 and
        recBase + recCount * recSize <= mvar.offset + mvar.len and
        recBase + recCount * recSize <= bytes.len:
      for i in 0 ..< recCount:
        let r = recBase + i * recSize
        d.mvarRecords.add(
          (
            tag: readU32(bytes, r),
            outer: readU16(bytes, r + 4),
            inner: readU16(bytes, r + 6),
          )
        )
    if storeOff != 0:
      d.mvarStore =
        parseItemVariationStore(bytes, mvar.offset + storeOff, mvar.len - storeOff)
  # GDEF 1.3+: the ItemVariationStore that GPOS VariationIndex
  # tables reference. Earlier versions and malformed tables leave an
  # empty store (contained); shaping then behaves statically.
  let gdef = d.tables.tableData(TagGdef)
  if gdef.ok and gdef.len >= 18 and readU16(bytes, gdef.offset) == 1u16 and
      readU16(bytes, gdef.offset + 2) >= 3u16:
    let varStoreOff = int(readU32(bytes, gdef.offset + 14))
    if varStoreOff != 0:
      d.gdefVarStore = parseItemVariationStore(
        bytes, gdef.offset + varStoreOff, gdef.len - varStoreOff
      )
  let gvar = d.tables.tableData(TagGvar)
  if gvar.ok:
    d.gvarHeader = some(parseGvarHeader(bytes, gvar.offset, gvar.len))
  d.bytes = move(bytes)
  result = SfntFont(data: box(move d))

proc copyBytes(data: openArray[uint8]): seq[uint8] =
  # One bulk copy of the caller's bytes; the font owns its copy.
  result = newSeqUninit[uint8](data.len)
  if data.len > 0:
    copyMem(addr result[0], unsafeAddr data[0], data.len)

proc parseFont*(data: openArray[uint8], faceIndex: int = 0): SfntFont =
  ## Parses a font from bytes, selecting a collection face by index.
  parseFontData(copyBytes(data), faceIndex)

proc parseFontString*(data: string, faceIndex: int = 0): SfntFont =
  ## Parses a font from a string, selecting a collection face by index.
  parseFontData(copyBytes(data.toOpenArrayByte(0, data.high)), faceIndex)

proc cmapMapUncached(f: SfntFont, cp: uint32): Option[uint32] =
  let off = f.cmapOffset
  if off < 0:
    return none(uint32)
  let cmap = f.face.cmapFast
  if cmap.offset != off or cmap.limit <= off or cmap.limit > f.bytes.len:
    return none(uint32)
  let gid = cmapFastLookup(f.bytes, cmap, cp)
  if gid == 0u32:
    none(uint32)
  else:
    some(gid)

proc mapUnicodeUncached(f: SfntFont, cp: uint32): Option[GlyphId]

when uncheckedShaping:
  # Wrapping signed overflow, not C undefined behavior, in position math.
  {.localPassC: "-fwrapv".}
  {.push checks: off.}
proc mapUnicode*(f: SfntFont, cp: uint32): Option[GlyphId] =
  ## Maps a codepoint, with symbol font fallback.
  if f.cmapOffset < 0:
    return none(GlyphId)
  template face(): untyped =
    f.face

  if cp == high(uint32) or face().cmapFast.offset != face().cmapOffset or
      face().cmapFast.limit <= face().cmapOffset or
      face().cmapFast.limit > face().bytes.len:
    return mapUnicodeUncached(f, cp)
  let slot = int(cp and 255u32)
  let cache = addr f.data.sharedVar.cmapCache[slot]
  let entry = cache[].load(moRelaxed)
  if (entry shr 32) == uint64(cp) + 1:
    let gid = uint32(entry and 0xFFFFFFFFu64)
    return
      if gid == 0u32:
        none(GlyphId)
      else:
        some(newGlyphId(gid))
  result = mapUnicodeUncached(f, cp)
  let gid = if result.isSome: result.get.value else: 0u32
  cache[].store(((uint64(cp) + 1) shl 32) or uint64(gid), moRelaxed)

when uncheckedShaping:
  {.pop.}

proc mapUnicodeUncached(f: SfntFont, cp: uint32): Option[GlyphId] =
  # Maps a codepoint, with symbol font fallback, bypassing the cache.
  let direct = cmapMapUncached(f, cp)
  if direct.isSome:
    return some(newGlyphId(direct.get))
  if f.isSymbol and cp < 0x100u32:
    let shifted = cmapMapUncached(f, cp + 0xF000u32)
    if shifted.isSome:
      return some(newGlyphId(shifted.get))
  # TODO: legacy Arabic PUA pages (0xB200/0xB300) with arabic shaper tables
  none(GlyphId)

proc mapUnicodeVariant*(f: SfntFont, base, selector: uint32): Option[GlyphId] =
  ## Maps a (base, variation selector) pair through cmap format 14.
  ## Default UVS entries resolve to the nominal glyph; non-default
  ## entries resolve to their mapped glyph. Returns none when the font
  ## has no format 14 subtable or the sequence is not covered.
  if f.cmap14Offset < 0:
    return none(GlyphId)
  let nominal = block:
    let d = cmapMapUncached(f, base)
    if d.isSome:
      some(d.get)
    elif f.isSymbol and base < 0x100u32:
      cmapMapUncached(f, base + 0xF000u32)
    else:
      none(uint32)
  let gid =
    cmap14VariantUncached(f.bytes, f.cmap14Offset, base, selector, f.numGlyphs, nominal)
  if gid.isNone:
    return none(GlyphId)
  some(newGlyphId(gid.get))

proc fontName*(
    f: SfntFont,
    nameID: uint16,
    platformID = 3u16,
    encodingID = 1u16,
    languageID = 0x0409u16,
): Option[string] =
  ## Returns the decoded `name` table string for an exact
  ## (platform, encoding, language, nameID) match, falling back to any
  ## record with the same nameID. Unicode/Windows strings decode from
  ## UTF-16BE; other platforms use a Latin-1 pass-through.
  for e in f.names:
    if e.nameID == nameID and e.platformID == platformID and e.encodingID == encodingID and
        e.languageID == languageID:
      return some(decodeNameBytes(e))
  for e in f.names:
    if e.nameID == nameID:
      return some(decodeNameBytes(e))
  none(string)

proc hAdvance*(f: SfntFont, gid: uint32): int32 {.inline.} =
  ## Returns the horizontal advance in font units. Glyphs past the long
  ## metrics reuse the last advance; missing metrics yield zero.
  let off = f.face.hmtxOffset
  let n = min(int(f.numHMetrics), f.face.hmtxLen div 4)
  if n <= 0 or off < 0 or off > f.bytes.len or n * 4 > f.bytes.len - off:
    return 0i32
  let base = off + int(min(gid, uint32(n - 1))) * 4
  int32(readU16Fast(f.bytes, base))

proc hSideBearing*(f: SfntFont, gid: uint32): int32 {.inline.} =
  ## Returns the horizontal side bearing in font units.
  let off = f.face.hmtxOffset
  let len = f.face.hmtxLen
  let n = min(int(f.numHMetrics), len div 4)
  if n <= 0 or off < 0 or off > f.bytes.len or len > f.bytes.len - off:
    return 0i32
  if gid < uint32(n):
    return int32(cast[int16](readU16Fast(f.bytes, off + int(gid) * 4 + 2)))
  let trailing = gid - uint32(n)
  if uint64(trailing) >= uint64((len - n * 4) div 2):
    return 0i32
  int32(cast[int16](readU16Fast(f.bytes, off + n * 4 + int(trailing) * 2)))

proc hAdvanceDelta*(f: SfntFont, gid: uint32, coords: seq[float32]): int32 =
  ## HVAR advance adjustment at normalized coordinates; 0 when the
  ## font has no usable HVAR data or the location is empty.
  if coords.len == 0:
    return 0i32
  deltaFor(f.hvarStore, mapVarIndex(f.hvarAdvMap, int(gid)), coords)

proc vAdvanceDelta*(f: SfntFont, gid: uint32, coords: seq[float32]): int32 =
  ## VVAR advance adjustment (same contract as `hAdvanceDelta`).
  if coords.len == 0:
    return 0i32
  deltaFor(f.vvarStore, mapVarIndex(f.vvarAdvMap, int(gid)), coords)

proc vAdvance*(f: SfntFont, gid: uint32): int32 =
  ## Returns the vertical advance, defaulting to units per em.
  if f.hasVMetrics:
    let vmtx = f.tableData(TagVmtx)
    if vmtx.ok:
      let n = int(f.numVMetrics)
      let g = int(gid)
      if n > 0:
        if g < n:
          return int32(u16be(f.bytes, vmtx.offset + g * 4))
        return int32(u16be(f.bytes, vmtx.offset + (n - 1) * 4))
  int32(f.unitsPerEm)

proc hheaMetric(f: SfntFont, at: int): int32 =
  # Reads one hhea int16 field; hhea is required, so a short table
  # only happens on corrupt input that still parsed.
  let hhea = f.tableData(TagHhea)
  if not hhea.ok or hhea.len < 36 or hhea.offset + at + 2 > f.bytes.len:
    return 0i32
  int32(readI16(f.bytes, hhea.offset + at))

proc hheaAscender*(f: SfntFont): int32 {.inline.} =
  ## Horizontal ascender in font units.
  f.hheaMetric(4)

proc hheaDescender*(f: SfntFont): int32 {.inline.} =
  ## Horizontal descender in font units.
  f.hheaMetric(6)

proc hheaLineGap*(f: SfntFont): int32 {.inline.} =
  ## Horizontal line gap in font units.
  f.hheaMetric(8)

proc vheaMetric(f: SfntFont, at: int): int32 =
  # Reads one vhea int16 field, 0 when the font has no vhea table.
  if not f.hasVMetrics:
    return 0i32
  let vhea = f.tableData(TagVhea)
  if not vhea.ok or vhea.len < 36 or vhea.offset + at + 2 > f.bytes.len:
    return 0i32
  int32(readI16(f.bytes, vhea.offset + at))

proc vheaAscender*(f: SfntFont): int32 {.inline.} =
  ## Vertical ascender in font units, 0 without vhea.
  f.vheaMetric(4)

proc vheaDescender*(f: SfntFont): int32 {.inline.} =
  ## Vertical descender in font units, 0 without vhea.
  f.vheaMetric(6)

proc vheaLineGap*(f: SfntFont): int32 {.inline.} =
  ## Vertical line gap in font units, 0 without vhea.
  f.vheaMetric(8)

proc os2TypoMetrics*(f: SfntFont): tuple[asc, desc: int32] =
  ## OS/2 sTypoAscender/sTypoDescender in font units, (0, 0) without
  ## an OS/2 table (mirrors skrifa `os2_vmetrics`, used for TrueType
  ## vertical phantom points).
  let os2 = f.tableData(TagOs2)
  if not os2.ok or os2.len < 72:
    return (0i32, 0i32)
  (int32(readI16(f.bytes, os2.offset + 68)), int32(readI16(f.bytes, os2.offset + 70)))

proc mvarDelta*(f: SfntFont, tag: uint32, coords: seq[float32]): int32 =
  ## MVAR metric adjustment for the tag at normalized coordinates; 0
  ## when the font has no usable MVAR data, the tag is absent, or the
  ## location is empty.
  if coords.len == 0:
    return 0i32
  for r in f.mvarRecords:
    if r.tag == tag:
      return deltaFor(f.mvarStore, (uint32(r.outer) shl 16) or uint32(r.inner), coords)
  0i32

proc glyphOffsets(f: SfntFont): tuple[ok: bool, starts, ends: seq[int]] =
  # Reads raw loca offsets for all glyphs.
  let loca = f.tableData(TagLoca)
  let glyf = f.tableData(TagGlyf)
  if not loca.ok or not glyf.ok:
    return (false, @[], @[])
  let n = int(f.numGlyphs)
  if n < 0:
    return (false, @[], @[])
  var starts = newSeq[int](n)
  var ends = newSeq[int](n)
  if f.locaFormat == 0i16:
    if loca.len < (n + 1) * 2:
      return (false, @[], @[])
    for i in 0 ..< n:
      let s = int(u16be(f.bytes, loca.offset + i * 2)) * 2
      let e = int(u16be(f.bytes, loca.offset + (i + 1) * 2)) * 2
      if s < 0 or e < s or glyf.offset + e > f.bytes.len:
        return (false, @[], @[])
      starts[i] = glyf.offset + s
      ends[i] = glyf.offset + e
  else:
    if loca.len < (n + 1) * 4:
      return (false, @[], @[])
    for i in 0 ..< n:
      let s = int(u32be(f.bytes, loca.offset + i * 4))
      let e = int(u32be(f.bytes, loca.offset + (i + 1) * 4))
      if s < 0 or e < s or glyf.offset + e > f.bytes.len:
        return (false, @[], @[])
      starts[i] = glyf.offset + s
      ends[i] = glyf.offset + e
  (true, starts, ends)

proc locaTable(f: SfntFont): ptr LocaTable =
  # Parsed on first use and shared by every copy of the font.
  f.data.sharedVar.loca.getOrPublish:
    let (ok, starts, ends) = glyphOffsets(f)
    LocaTable(ok: ok, starts: starts, ends: ends)

proc cachedGlyphOffsets*(f: SfntFont): tuple[ok: bool, starts, ends: seq[int]] =
  ## Returns an owned copy of the glyph offset table.
  let cache = f.locaTable()
  (cache.ok, cache.starts, cache.ends)

proc glyphDataRange(cache: LocaTable, gid: uint32): tuple[ok: bool, off, len: int] =
  if not cache.ok or gid >= uint32(cache.starts.len):
    return (false, 0, 0)
  let s = cache.starts[int(gid)]
  let e = cache.ends[int(gid)]
  if e < s:
    return (false, 0, 0)
  (true, s, e - s)

proc glyphDataRange*(f: SfntFont, gid: uint32): tuple[ok: bool, off, len: int] =
  ## Byte range of the `glyf` data for `gid`, or ok=false when the font
  ## has no glyf table or the id is out of range. Empty glyphs report
  ## len 0.
  f.locaTable()[].glyphDataRange(gid)

proc glyphBoundsUnscaled*(
    f: SfntFont, gid: uint32
): Option[tuple[xMin, yMin, xMax, yMax: int32]] =
  let (ok, s, len) = f.glyphDataRange(gid)
  if not ok or len < 10:
    return none(tuple[xMin, yMin, xMax, yMax: int32])
  let numContours = readI16(f.bytes, s)
  if numContours == 0i16:
    return none(tuple[xMin, yMin, xMax, yMax: int32])
  if numContours < 0i16:
    # Composite glyphs: no header box; use glyphBoundsComputed, which
    # walks the components.
    return none(tuple[xMin, yMin, xMax, yMax: int32])
  some(
    (
      int32(readI16(f.bytes, s + 2)),
      int32(readI16(f.bytes, s + 4)),
      int32(readI16(f.bytes, s + 6)),
      int32(readI16(f.bytes, s + 8)),
    )
  )

proc numFaces*(data: openArray[uint8]): int =
  ## Counts faces in a font or collection.
  if data.len < 12:
    raise newException(FontError, "font too small")
  var magic =
    (uint32(data[0]) shl 24) or (uint32(data[1]) shl 16) or (uint32(data[2]) shl 8) or
    uint32(data[3])
  if magic == 0x74746366u32:
    if data.len < 12:
      raise newException(FontError, "font too small")
    int(
      (uint32(data[8]) shl 24) or (uint32(data[9]) shl 16) or (uint32(data[10]) shl 8) or
        uint32(data[11])
    )
  else:
    1

# ---------------------------------------------------------------------------
# Outlines (glyf / CFF)
# ---------------------------------------------------------------------------

proc hasGvar*(f: SfntFont): bool {.inline.} =
  ## True when the font holds a gvar table.
  f.tableData(TagGvar).ok

proc rawGlyphContours*(
    f: SfntFont, gid: uint32, coords: seq[float32] = @[]
): Option[seq[TTContour]] =
  ## File point numbering for `gid` (no implicit-midpoint
  ## materialization, no closing-point duplication): bytecode point
  ## indices address exactly these points in order, so the TrueType
  ## interpreter must build zones from here, not from the DrawOp
  ## round-tripped `glyphOutline` (which resolves implied midpoints
  ## and would shift every index past the first curve).
  let cache = f.locaTable()
  let (ok, off, len) = cache[].glyphDataRange(gid)
  if not ok or len < 10:
    return none(seq[TTContour])
  proc at(id: uint32): tuple[ok: bool, off: int, len: int] {.closure.} =
    cache[].glyphDataRange(id)

  if coords.len > 0:
    if f.face.gvarHeader.isSome:
      return decodeGlyphOutlines(
        f.bytes, off, len, at, 0, gid, f.face.gvarHeader.get, f.bytes, coords
      )
  decodeGlyphOutlines(f.bytes, off, len, at, 0, gid)

proc drawGlyf(
    f: SfntFont,
    gid: uint32,
    cb: proc(op: DrawOp) {.closure.},
    coords: seq[float32] = @[],
): bool =
  # Emits a TrueType outline with variation tuning.
  let contours = f.rawGlyphContours(gid, coords)
  if contours.isNone or contours.get.len == 0:
    return false
  emitContours(contours.get, cb)
  true

proc drawCff(
    f: SfntFont,
    gid: uint32,
    cb: proc(op: DrawOp) {.closure.},
    coords: seq[float32] = @[],
): bool =
  # Emits a CFF or CFF2 outline, preferring CFF2 when present.
  let t2 = f.tableData(TagCff2)
  if t2.ok:
    let c = parseCff2(f.bytes, t2.offset, t2.len, int32(f.unitsPerEm))
    if c.isNone:
      return false
    return drawCffGlyph(c.get, gid, cb, coords)
  let t = f.tableData(TagCff)
  if not t.ok:
    return false
  let c = parseCff(f.bytes, t.offset, t.len, int32(f.unitsPerEm))
  if c.isNone:
    return false
  drawCffGlyph(c.get, gid, cb)

proc drawGlyph*(
    f: SfntFont,
    gid: uint32,
    cb: proc(op: DrawOp) {.closure.},
    coords: seq[float32] = @[],
): bool =
  ## Emits the outline of `gid` as draw ops. TrueType `glyf` outlines
  ## take precedence when present, otherwise the CFF table is used.
  ## `coords` are normalized variation coordinates for `gvar`
  ## (CFF2 blending is a follow-up). Returns false when the glyph has
  ## no usable outline.
  let loca = f.tableData(TagLoca)
  let glyf = f.tableData(TagGlyf)
  if loca.ok and glyf.ok:
    return f.drawGlyf(gid, cb, coords)
  f.drawCff(gid, cb, coords)

proc glyphOutline*(
    f: SfntFont, gid: uint32, coords: seq[float32] = @[]
): Option[GlyphOutline] =
  ## Collects `drawGlyph` into a value outline.
  var b = OutlineBuilder()
  if not b.collectInto(
    proc(cb: proc(op: DrawOp) {.closure.}): bool =
      f.drawGlyph(gid, cb, coords)
  ):
    return none(GlyphOutline)
  some(b.finish())

proc glyphBoundsComputed*(
    f: SfntFont, gid: uint32
): Option[tuple[xMin, yMin, xMax, yMax: int32]] =
  ## Bounding box computed from the decoded outline. Covers composite
  ## glyphs and CFF outlines, for which the `glyf` header box is
  ## unavailable.
  let o = f.glyphOutline(gid)
  if o.isNone:
    return none(tuple[xMin, yMin, xMax, yMax: int32])
  outlineBounds(o.get)
