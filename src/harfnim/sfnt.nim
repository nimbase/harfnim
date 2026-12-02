when defined(nimony):
  {.feature: "lenientnils".}
  import ./compat

import std/options

import ./buffer
import ./draw
import ./glyf
import ./gvar
import ./varstore
import ./cff

type
  FontError* = object of CatchableError
  FontErrorRef* = ref FontError
    ## Exception type used by Nimony callers of the SFNT parser.

  TableEntry* = object
    ## Font table directory entry.
    tag*: uint32
    ## Table tag.
    offset*: int
    ## Byte offset of the table.
    length*: int
    ## Byte length of the table.

  NameEntry* = object
    ## Name table record.
    platformID*: uint16
    ## Platform id.
    encodingID*: uint16
    ## Encoding id.
    languageID*: uint16
    ## Language id.
    nameID*: uint16
    ## Name id.
    bytes*: seq[uint8]
    ## Raw name bytes.

  FvarAxis* = object
    ## Variable font axis.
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
    nameID*: uint16
    ## Name table id.

  AvarSegment* = tuple[fromV, toV: float32]
    ## Avar remapping segment.

  SfntFont* = ref object
    ## Parsed font handle. A ref so copies share the (large) table bytes
    ## instead of deep-copying megabytes per call (Nim seq `=` is a deep
    ## copy); the parsed data is immutable, so sharing is safe. The
    ## lazily filled `locaCache` rides along through copies.
    bytes*: seq[uint8]
    ## Raw font bytes shared by copies.
    tables*: seq[TableEntry]
    ## Table directory entries.
    unitsPerEm*: uint16
    ## Design units per em.
    numGlyphs*: uint16
    ## Glyph count.
    numHMetrics*: uint16
    ## Horizontal metric count.
    locaFormat*: int16
    ## Short or long loca offsets.
    hasVMetrics*: bool
    ## True when vertical metrics exist.
    numVMetrics*: uint16
    ## Vertical metric count.
    isSymbol*: bool
    ## True for symbol encoded fonts.
    cmapOffset*: int
    ## Selected cmap subtable offset.
    cmap14Offset*: int
    ## Format 14 subtable offset or -1.
    names*: seq[NameEntry]
    ## Name records.
    fvarAxes*: seq[FvarAxis]
    ## Variation axes.
    avarMaps*: seq[seq[AvarSegment]]
    ## Per-axis avar maps.
    hvarStore*: VarStore
    ## Horizontal advance variation store.
    hvarAdvMap*: DeltaSetIndexMap
    ## Horizontal advance index map.
    vvarStore*: VarStore
    ## Vertical advance variation store.
    vvarAdvMap*: DeltaSetIndexMap
    ## Vertical advance index map.
    mvarStore*: VarStore
    ## Metrics variation store.
    mvarRecords*: seq[MvarRecord]
    ## Metrics value records (tag plus delta-set indexes).
    gdefVarStore*: VarStore
    ## GDEF item variation store.
    locaCache*: LocaCache
    ## Lazily parsed loca offsets.

  LocaCache* = ref object
    ## Lazily parsed `loca` offsets. Created once per parsed font and
    ## shared through SfntFont copies (same pattern as the shaper's
    ## outline cache); the table bytes are immutable so no invalidation
    ## is needed.
    done*: bool
    ## True once parsing was attempted.
    ok*: bool
    ## True when parsing succeeded.
    starts*: seq[int]
    ## Glyph start offsets.
    ends*: seq[int]
    ## Glyph end offsets.

when defined(nimony):
  {.pragma: fontRaises, raises: FontErrorRef.}
else:
  {.pragma: fontRaises.}

template fontValueOr*(value, fallback: untyped): untyped =
  ## Contains malformed font data when a Nimony caller has no error channel.
  when defined(nimony):
    try:
      value
    except FontErrorRef:
      fallback
  else:
    value

proc tagOf(a, b, c, d: char): uint32 =
  # Builds a tag from four characters.
  (uint32(uint8(a)) shl 24) or (uint32(uint8(b)) shl 16) or
    (uint32(uint8(c)) shl 8) or uint32(uint8(d))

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

proc checkBounds(bytes: openArray[uint8], off, size: int) {.fontRaises.} =
  # Raises FontError when the range leaves the buffer.
  if off < 0 or size < 0 or off + size > bytes.len:
    raise newException(FontError, "font data out of bounds")

proc u8at(bytes: openArray[uint8], off: int): uint8 {.fontRaises.} =
  # Reads one byte with bounds checking.
  checkBounds(bytes, off, 1)
  bytes[off]

proc readU16*(bytes: openArray[uint8], off: int): uint16 {.fontRaises.} =
  ## Reads a big endian uint16 with bounds checking.
  checkBounds(bytes, off, 2)
  (uint16(bytes[off]) shl 8) or uint16(bytes[off + 1])

proc readI16*(bytes: openArray[uint8], off: int): int16 {.fontRaises.} =
  ## Reads a big endian int16 with bounds checking.
  cast[int16](readU16(bytes, off))

proc readU32*(bytes: openArray[uint8], off: int): uint32 {.fontRaises.} =
  ## Reads a big endian uint32 with bounds checking.
  checkBounds(bytes, off, 4)
  (uint32(bytes[off]) shl 24) or (uint32(bytes[off + 1]) shl 16) or
    (uint32(bytes[off + 2]) shl 8) or uint32(bytes[off + 3])

proc readU24*(bytes: openArray[uint8], off: int): uint32 {.fontRaises.} =
  ## Reads a big endian uint24 with bounds checking.
  checkBounds(bytes, off, 3)
  (uint32(bytes[off]) shl 16) or (uint32(bytes[off + 1]) shl 8) or
    uint32(bytes[off + 2])

proc readI24*(bytes: openArray[uint8], off: int): int32 {.fontRaises.} =
  ## Reads a big endian int24 with sign extension.
  let u = readU24(bytes, off)
  if (u and 0x800000u32) != 0u32:
    int32(u or 0xFF000000u32)
  else:
    int32(u)

proc readOffset24*(bytes: openArray[uint8], off: int): int {.fontRaises.} =
  ## Reads a 24 bit offset as an int.
  int(readU24(bytes, off))

proc readOffset32*(bytes: openArray[uint8], off: int): int {.fontRaises.} =
  ## Reads a 32 bit offset as an int.
  int(readU32(bytes, off))

proc u16be(bytes: seq[uint8], off: int): uint16 {.used, fontRaises.} =
  # Legacy big endian uint16 reader.
  readU16(bytes, off)

proc i16be(bytes: seq[uint8], off: int): int16 {.used, fontRaises.} =
  # Legacy big endian int16 reader.
  readI16(bytes, off)

proc u24be(bytes: seq[uint8], off: int): uint32 {.used, fontRaises.} =
  # Legacy big endian uint24 reader.
  checkBounds(bytes, off, 3)
  (uint32(bytes[off]) shl 16) or (uint32(bytes[off + 1]) shl 8) or
    uint32(bytes[off + 2])

proc u32be(bytes: seq[uint8], off: int): uint32 {.used, fontRaises.} =
  # Legacy big endian uint32 reader.
  readU32(bytes, off)

proc findTable(f: SfntFont, tag: uint32): int =
  # Finds a table index, -1 when absent.
  for i in 0 ..< f.tables.len:
    let t {.cursor.} = f.tables[i]
    if t.tag == tag:
      return i
  -1

proc hasTable*(f: SfntFont, tag: uint32): bool =
  ## True when the font holds the table.
  f.findTable(tag) >= 0

proc tableData*(f: SfntFont, tag: uint32): tuple[ok: bool, offset, len: int] =
  ## Returns table offset and length, reporting absence.
  let i = f.findTable(tag)
  if i < 0:
    (false, 0, 0)
  else:
    (true, f.tables[i].offset, f.tables[i].length)

proc parseCmapSelection(bytes: seq[uint8], cmapOff: int): tuple[
    subtable: int, isSymbol: bool] {.fontRaises.} =
  # Picks the best cmap subtable by platform preference.
  let numTables = int(u16be(bytes, cmapOff + 2))
  type Rec = tuple[plat, enc: uint16, off: int]
  var recs: seq[Rec] = @[]
  for i in 0 ..< numTables:
    let base = cmapOff + 4 + i * 8
    recs.add((u16be(bytes, base), u16be(bytes, base + 2),
      cmapOff + int(u32be(bytes, base + 4))))
  const pref: array[6, tuple[p, e: uint16]] = [
    (3u16, 10u16), (0u16, 4u16), (3u16, 1u16), (0u16, 3u16), (0u16, 0u16),
    (3u16, 0u16),
  ]
  for (p, e) in pref:
    for r in recs:
      if r.plat == p and r.enc == e:
        return (r.off, p == 3u16 and e == 0u16)
  (-1, false)

proc findCmap14Offset(bytes: seq[uint8], cmapOff: int): int {.fontRaises.} =
  ## Absolute offset of the first format 14 (UVS) subtable, or -1.
  ## Malformed entries are skipped; never raises beyond the caller's
  ## bounds checking.
  if cmapOff < 0 or cmapOff + 4 > bytes.len:
    return -1
  let numTables = int(readU16(bytes, cmapOff + 2))
  if cmapOff + 4 + numTables * 8 > bytes.len:
    return -1
  for i in 0 ..< numTables:
    let base = cmapOff + 4 + i * 8
    let sub = cmapOff + int(readU32(bytes, base + 4))
    if sub < 0 or sub + 2 > bytes.len:
      continue
    if readU16(bytes, sub) == 14u16:
      return sub
  -1

proc readU24At(bytes: seq[uint8], off: int): uint32 =
  # Reads an unchecked big endian uint24.
  (uint32(bytes[off]) shl 16) or (uint32(bytes[off + 1]) shl 8) or
    uint32(bytes[off + 2])

proc cmap14VariantUncached(bytes: seq[uint8], sub: int, base,
    selector: uint32, numGlyphs: uint16,
    nominal: Option[uint32]): Option[uint32] {.fontRaises.} =
  ## Resolves one (base, selector) pair through a format 14 subtable.
  ## Non-default mappings win; default ranges fall back to the nominal
  ## glyph. Malformed data yields none (contained, like other cmap
  ## lookups) rather than raising.
  if sub < 0 or sub + 10 > bytes.len:
    return none(uint32)
  if readU16(bytes, sub) != 14u16:
    return none(uint32)
  let length = int(readU32(bytes, sub + 2))
  if length < 10 or sub + length > bytes.len:
    return none(uint32)
  let numRecords = int(readU32(bytes, sub + 6))
  if numRecords < 0 or sub + 10 + numRecords * 11 > sub + length:
    return none(uint32)
  # Records are sorted by selector; binary search them.
  var lo = 0
  var hi = numRecords
  var found = -1
  while lo < hi:
    let mid = (lo + hi) shr 1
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
  let defaultOff = int(readU32(bytes, recOff + 3))
  let nonDefaultOff = int(readU32(bytes, recOff + 7))
  if nonDefaultOff != 0:
    let t = sub + nonDefaultOff
    if t >= sub and t + 4 <= sub + length and t + 4 <= bytes.len:
      let numMappings = int(readU32(bytes, t))
      if numMappings >= 0 and t + 4 + numMappings * 5 <= sub + length and
          t + 4 + numMappings * 5 <= bytes.len:
        var l2 = 0
        var h2 = numMappings
        while l2 < h2:
          let m2 = (l2 + h2) shr 1
          let u = readU24At(bytes, t + 4 + m2 * 5)
          if u < base:
            l2 = m2 + 1
          elif u > base:
            h2 = m2
          else:
            let gid = readU16(bytes, t + 4 + m2 * 5 + 3)
            if gid == 0u16 or uint32(gid) >= uint32(numGlyphs):
              return none(uint32)
            return some(uint32(gid))
  if defaultOff != 0:
    let t = sub + defaultOff
    if t >= sub and t + 4 <= sub + length and t + 4 <= bytes.len:
      let numRanges = int(readU32(bytes, t))
      if numRanges >= 0 and t + 4 + numRanges * 4 <= sub + length and
          t + 4 + numRanges * 4 <= bytes.len:
        var l3 = 0
        var h3 = numRanges
        while l3 < h3:
          let m3 = (l3 + h3) shr 1
          let s = readU24At(bytes, t + 4 + m3 * 4)
          let e = s + uint32(bytes[t + 4 + m3 * 4 + 3])
          if base < s:
            h3 = m3
          elif base > e:
            l3 = m3 + 1
          else:
            return nominal
  none(uint32)

proc parseNameRecords(bytes: seq[uint8], tableOff, tableLen: int): seq[
    NameEntry] {.fontRaises.} =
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
    result.add(NameEntry(platformID: readU16(bytes, base),
      encodingID: readU16(bytes, base + 2),
      languageID: readU16(bytes, base + 4),
      nameID: readU16(bytes, base + 6), bytes: raw))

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

proc fixedToFloat*(v: int32): float32 =
  ## Converts 16.16 fixed point to float.
  float32(v) / 65536.0f32

proc f2dot14ToFloat*(v: int16): float32 =
  ## Converts 2.14 fixed point to float.
  float32(v) / 16384.0f32

proc parseFvarAxes*(bytes: seq[uint8], tableOff, tableLen: int): seq[
    FvarAxis] {.fontRaises.} =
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
    result.add(FvarAxis(
      tag: readU32(bytes, base),
      min: fixedToFloat(cast[int32](readU32(bytes, base + 4))),
      default: fixedToFloat(cast[int32](readU32(bytes, base + 8))),
      max: fixedToFloat(cast[int32](readU32(bytes, base + 12))),
      hidden: (readU16(bytes, base + 16) and 0x0001u16) != 0u16,
      nameID: readU16(bytes, base + 18)))

proc parseAvarMaps*(bytes: seq[uint8], tableOff, tableLen,
    axisCount: int): seq[seq[AvarSegment]] {.fontRaises.} =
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

proc parseFontData(bytes: seq[uint8], faceIndex: int): SfntFont {.fontRaises.} =
  # Parses one face from raw bytes, handling TTC collections.
  if bytes.len < 12:
    raise newException(FontError, "font too small for offset table")
  let magic = u32be(bytes, 0)
  var fontOff = 0
  if magic == 0x74746366u32:
    let numFonts = int(u32be(bytes, 8))
    if faceIndex < 0 or faceIndex >= numFonts:
      raise newException(FontError, "face index out of range")
    fontOff = int(u32be(bytes, 12 + faceIndex * 4))
  elif magic notin [0x00010000u32, 0x4F54544Fu32, 0x74727565u32, 0x74797031u32]:
    raise newException(FontError, "not a TrueType/OpenType font")
  let numTables = int(u16be(bytes, fontOff + 4))
  if bytes.len < fontOff + 12 + numTables * 16:
    raise newException(FontError, "font too small for table directory")
  var tables: seq[TableEntry] = @[]
  for i in 0 ..< numTables:
    let base = fontOff + 12 + i * 16
    let tag = u32be(bytes, base)
    # Table offsets are from the start of the file, even inside a TTC.
    let off = int(u32be(bytes, base + 8))
    let len = int(u32be(bytes, base + 12))
    if off < 0 or len < 0 or off + len > bytes.len:
      raise newException(FontError, "table out of bounds")
    tables.add(TableEntry(tag: tag, offset: off, length: len))
  new(result)
  result.bytes = bytes
  result.tables = tables
  result.locaCache = LocaCache()
  result.cmapOffset = -1
  let head = result.tableData(TagHead)
  if not head.ok or head.len < 54:
    raise newException(FontError, "missing or short head table")
  result.unitsPerEm = u16be(bytes, head.offset + 18)
  result.locaFormat = i16be(bytes, head.offset + 50)
  let maxp = result.tableData(TagMaxp)
  if not maxp.ok or maxp.len < 6:
    raise newException(FontError, "missing or short maxp table")
  result.numGlyphs = u16be(bytes, maxp.offset + 4)
  let hhea = result.tableData(TagHhea)
  if not hhea.ok or hhea.len < 36:
    raise newException(FontError, "missing or short hhea table")
  result.numHMetrics = u16be(bytes, hhea.offset + 34)
  let vhea = result.tableData(TagVhea)
  if vhea.ok and vhea.len >= 36:
    result.hasVMetrics = true
    result.numVMetrics = u16be(bytes, vhea.offset + 34)
  let cmap = result.tableData(TagCmap)
  if cmap.ok and cmap.len >= 4:
    let (sub, sym) = parseCmapSelection(bytes, cmap.offset)
    result.cmapOffset = sub
    result.isSymbol = sym
    result.cmap14Offset = findCmap14Offset(bytes, cmap.offset)
  else:
    result.cmap14Offset = -1
  let name = result.tableData(TagName)
  if name.ok:
    result.names = parseNameRecords(bytes, name.offset, name.len)
  else:
    result.names = @[]
  let fvar = result.tableData(TagFvar)
  if fvar.ok:
    result.fvarAxes = parseFvarAxes(bytes, fvar.offset, fvar.len)
  else:
    result.fvarAxes = @[]
  let avar = result.tableData(TagAvar)
  if avar.ok and result.fvarAxes.len > 0:
    result.avarMaps = parseAvarMaps(bytes, avar.offset, avar.len,
      result.fvarAxes.len)
  else:
    result.avarMaps = newSeq[seq[AvarSegment]](result.fvarAxes.len)
  let hvar = result.tableData(TagHvar)
  if hvar.ok and hvar.len >= 20 and
      readU16(bytes, hvar.offset) == 1u16:
    let storeOff = int(readU32(bytes, hvar.offset + 4))
    let advOff = int(readU32(bytes, hvar.offset + 8))
    if storeOff != 0:
      result.hvarStore = parseItemVariationStore(bytes,
        hvar.offset + storeOff, hvar.len - storeOff)
    if advOff != 0 and result.hvarStore.ok:
      result.hvarAdvMap = parseDeltaSetIndexMap(bytes,
        hvar.offset + advOff, hvar.len - advOff)
  let vvar = result.tableData(TagVvar)
  if vvar.ok and vvar.len >= 20 and
      readU16(bytes, vvar.offset) == 1u16:
    let storeOff = int(readU32(bytes, vvar.offset + 4))
    let advOff = int(readU32(bytes, vvar.offset + 8))
    if storeOff != 0:
      result.vvarStore = parseItemVariationStore(bytes,
        vvar.offset + storeOff, vvar.len - storeOff)
    if advOff != 0 and result.vvarStore.ok:
      result.vvarAdvMap = parseDeltaSetIndexMap(bytes,
        vvar.offset + advOff, vvar.len - advOff)
  let mvar = result.tableData(TagMvar)
  if mvar.ok and mvar.len >= 14 and
      readU16(bytes, mvar.offset) == 1u16:
    let recSize = int(readU16(bytes, mvar.offset + 6))
    let recCount = int(readU16(bytes, mvar.offset + 8))
    let storeOff = int(readU32(bytes, mvar.offset + 10))
    let recBase = mvar.offset + 14
    if recSize >= 8 and recCount >= 0 and
        recBase + recCount * recSize <= mvar.offset + mvar.len and
        recBase + recCount * recSize <= bytes.len:
      for i in 0 ..< recCount:
        let r = recBase + i * recSize
        result.mvarRecords.add((tag: readU32(bytes, r),
          outer: readU16(bytes, r + 4), inner: readU16(bytes, r + 6)))
    if storeOff != 0:
      result.mvarStore = parseItemVariationStore(bytes,
        mvar.offset + storeOff, mvar.len - storeOff)
  # GDEF 1.3+: the ItemVariationStore that GPOS VariationIndex
  # tables reference. Earlier versions and malformed tables leave an
  # empty store (contained); shaping then behaves statically.
  let gdef = result.tableData(TagGdef)
  if gdef.ok and gdef.len >= 18 and
      readU16(bytes, gdef.offset) == 1u16 and
      readU16(bytes, gdef.offset + 2) >= 3u16:
    let varStoreOff = int(readU32(bytes, gdef.offset + 14))
    if varStoreOff != 0:
      result.gdefVarStore = parseItemVariationStore(bytes,
        gdef.offset + varStoreOff, gdef.len - varStoreOff)

proc parseFont*(data: openArray[uint8], faceIndex: int = 0): SfntFont {.fontRaises.} =
  ## Parses a font from bytes, selecting a collection face by index.
  var bytes = newSeq[uint8](data.len)
  for i, b in data:
    bytes[i] = b
  parseFontData(bytes, faceIndex)

proc parseFontString*(data: string, faceIndex: int = 0): SfntFont {.fontRaises.} =
  ## Parses a font from a string, selecting a collection face by index.
  var bytes = newSeq[uint8](data.len)
  for i, c in data:
    bytes[i] = uint8(c)
  parseFontData(bytes, faceIndex)

proc cmapFormat4Map(bytes: seq[uint8], off: int, cp: uint32): Option[uint32] {.fontRaises.} =
  # Maps through a format 4 segment subtable.
  if cp > 0xFFFFu32:
    return none(uint32)
  let c = uint16(cp)
  let segCount = int(u16be(bytes, off + 6)) div 2
  if segCount <= 0 or bytes.len < off + 16 + segCount * 8:
    raise newException(FontError, "short cmap format 4")
  let endBase = off + 14
  var seg = -1
  for i in 0 ..< segCount:
    if c <= u16be(bytes, endBase + i * 2):
      seg = i
      break
  if seg < 0:
    return none(uint32)
  let startBase = endBase + segCount * 2 + 2
  let start = u16be(bytes, startBase + seg * 2)
  if c < start:
    return none(uint32)
  let delta = i16be(bytes, startBase + segCount * 2 + seg * 2)
  let rangeBase = startBase + segCount * 4
  let rangeOff = u16be(bytes, rangeBase + seg * 2)
  var gid: uint32
  if rangeOff == 0u16:
    gid = (uint32(c) + uint32(int32(delta))) and 0xFFFFu32
  else:
    let p = rangeBase + seg * 2 + int(rangeOff) + int(c - start) * 2
    let raw = u16be(bytes, p)
    if raw == 0u16:
      return none(uint32)
    gid = (uint32(raw) + uint32(int32(delta))) and 0xFFFFu32
  if gid == 0u32:
    none(uint32)
  else:
    some(gid)

proc cmapFormat12Map(bytes: seq[uint8], off: int, cp: uint32): Option[uint32] {.fontRaises.} =
  # Maps through a format 12 or 13 group subtable.
  let numGroups = int(u32be(bytes, off + 12))
  if bytes.len < off + 16 + numGroups * 12:
    raise newException(FontError, "short cmap format 12/13")
  let is12 = u16be(bytes, off) == 12u16
  var lo = 0
  var hi = numGroups
  while lo < hi:
    let mid = (lo + hi) shr 1
    let base = off + 16 + mid * 12
    let first = u32be(bytes, base)
    let last = u32be(bytes, base + 4)
    if cp < first:
      hi = mid
    elif cp > last:
      lo = mid + 1
    else:
      let glyph = u32be(bytes, base + 8)
      if is12:
        let gid = glyph + (cp - first)
        return if gid == 0u32: none(uint32) else: some(gid)
      else:
        return if glyph == 0u32: none(uint32) else: some(glyph)
  none(uint32)

proc cmapMapUncached(f: SfntFont, cp: uint32): Option[uint32] {.fontRaises.} =
  # Maps through the selected subtable without caching.
  if f.cmapOffset < 0:
    return none(uint32)
  let bytes = f.bytes
  let off = f.cmapOffset
  let format = u16be(bytes, off)
  case format
  of 0u16:
    if cp > 0xFFu32 or bytes.len < off + 262:
      return none(uint32)
    let gid = uint32(u8at(bytes, off + 6 + int(cp)))
    if gid == 0u32: none(uint32) else: some(gid)
  of 4u16:
    cmapFormat4Map(bytes, off, cp)
  of 6u16:
    let first = uint32(u16be(bytes, off + 8))
    let count = int(u16be(bytes, off + 10))
    if cp < first or cp - first >= uint32(count):
      return none(uint32)
    if bytes.len < off + 12 + count * 2:
      raise newException(FontError, "short cmap format 6")
    let gid = uint32(u16be(bytes, off + 12 + int(cp - first) * 2))
    if gid == 0u32: none(uint32) else: some(gid)
  of 10u16:
    let first = u32be(bytes, off + 8)
    let count = int(u32be(bytes, off + 12))
    if cp < first or cp - first >= uint32(count):
      return none(uint32)
    if bytes.len < off + 16 + count * 2:
      raise newException(FontError, "short cmap format 10")
    let gid = uint32(u16be(bytes, off + 16 + int(cp - first) * 2))
    if gid == 0u32: none(uint32) else: some(gid)
  of 12u16, 13u16:
    cmapFormat12Map(bytes, off, cp)
  else:
    none(uint32)

proc mapUnicode*(f: SfntFont, cp: uint32): Option[GlyphId] {.fontRaises.} =
  ## Maps a codepoint, with symbol font fallback.
  let direct = cmapMapUncached(f, cp)
  if direct.isSome:
    return some(newGlyphId(direct.get))
  if f.isSymbol and cp < 0x100u32:
    let shifted = cmapMapUncached(f, cp + 0xF000u32)
    if shifted.isSome:
      return some(newGlyphId(shifted.get))
  # TODO: legacy Arabic PUA pages (0xB200/0xB300) with arabic shaper tables
  none(GlyphId)

proc mapUnicodeVariant*(f: SfntFont, base,
    selector: uint32): Option[GlyphId] {.fontRaises.} =
  ## Maps a (base, variation selector) pair through cmap format 14.
  ## Default UVS entries resolve to the nominal glyph; non-default
  ## entries resolve to their mapped glyph. Returns none when the font
  ## has no format 14 subtable or the sequence is not covered.
  if f.cmap14Offset < 0:
    return none(GlyphId)
  let nominal =
    block:
      let d = cmapMapUncached(f, base)
      if d.isSome: some(d.get)
      elif f.isSymbol and base < 0x100u32:
        cmapMapUncached(f, base + 0xF000u32)
      else: none(uint32)
  let gid = cmap14VariantUncached(f.bytes, f.cmap14Offset, base, selector,
    f.numGlyphs, nominal)
  if gid.isNone:
    return none(GlyphId)
  some(newGlyphId(gid.get))

proc fontName*(f: SfntFont, nameID: uint16, platformID = 3u16,
    encodingID = 1u16, languageID = 0x0409u16): Option[string] =
  ## Returns the decoded `name` table string for an exact
  ## (platform, encoding, language, nameID) match, falling back to any
  ## record with the same nameID. Unicode/Windows strings decode from
  ## UTF-16BE; other platforms use a Latin-1 pass-through.
  for i in 0 ..< f.names.len:
    let e {.cursor.} = f.names[i]
    if e.nameID == nameID and e.platformID == platformID and
        e.encodingID == encodingID and e.languageID == languageID:
      return some(decodeNameBytes(e))
  for i in 0 ..< f.names.len:
    let e {.cursor.} = f.names[i]
    if e.nameID == nameID:
      return some(decodeNameBytes(e))
  none(string)

proc hAdvanceRaw(f: SfntFont, gid: uint32): tuple[adv: uint16, lsb: int16] {.fontRaises.} =
  # Reads raw horizontal metrics with metric count fallback.
  let hmtx = f.tableData(TagHmtx)
  if not hmtx.ok:
    raise newException(FontError, "missing hmtx table")
  let bytes = f.bytes
  let n = int(f.numHMetrics)
  let g = int(gid)
  if n <= 0:
    raise newException(FontError, "no horizontal metrics")
  if g < n:
    let base = hmtx.offset + g * 4
    (u16be(bytes, base), i16be(bytes, base + 2))
  else:
    let base = hmtx.offset + (n - 1) * 4
    let adv = u16be(bytes, base)
    let lsbOff = hmtx.offset + n * 4 + (g - n) * 2
    let lsb =
      if lsbOff + 2 <= hmtx.offset + hmtx.len: i16be(bytes, lsbOff)
      else: 0i16
    (adv, lsb)

proc hAdvance*(f: SfntFont, gid: uint32): int32 {.fontRaises.} =
  ## Returns the horizontal advance in font units.
  int32(hAdvanceRaw(f, gid).adv)

proc hSideBearing*(f: SfntFont, gid: uint32): int32 {.fontRaises.} =
  ## Returns the horizontal side bearing in font units.
  int32(hAdvanceRaw(f, gid).lsb)

proc hAdvanceDelta*(f: SfntFont, gid: uint32,
    coords: seq[float32]): int32 =
  ## HVAR advance adjustment at normalized coordinates; 0 when the
  ## font has no usable HVAR data or the location is empty.
  if coords.len == 0:
    return 0i32
  deltaFor(f.hvarStore, mapVarIndex(f.hvarAdvMap, int(gid)), coords)

proc vAdvanceDelta*(f: SfntFont, gid: uint32,
    coords: seq[float32]): int32 =
  ## VVAR advance adjustment (same contract as `hAdvanceDelta`).
  if coords.len == 0:
    return 0i32
  deltaFor(f.vvarStore, mapVarIndex(f.vvarAdvMap, int(gid)), coords)

proc vAdvance*(f: SfntFont, gid: uint32): int32 {.fontRaises.} =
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

proc hheaMetric(f: SfntFont, at: int): int32 {.fontRaises.} =
  # Reads one hhea int16 field; hhea is required, so a short table
  # only happens on corrupt input that still parsed.
  let hhea = f.tableData(TagHhea)
  if not hhea.ok or hhea.len < 36 or hhea.offset + at + 2 > f.bytes.len:
    return 0i32
  int32(readI16(f.bytes, hhea.offset + at))

proc hheaAscender*(f: SfntFont): int32 {.fontRaises.} =
  ## Horizontal ascender in font units.
  f.hheaMetric(4)

proc hheaDescender*(f: SfntFont): int32 {.fontRaises.} =
  ## Horizontal descender in font units.
  f.hheaMetric(6)

proc hheaLineGap*(f: SfntFont): int32 {.fontRaises.} =
  ## Horizontal line gap in font units.
  f.hheaMetric(8)

proc vheaMetric(f: SfntFont, at: int): int32 {.fontRaises.} =
  # Reads one vhea int16 field, 0 when the font has no vhea table.
  if not f.hasVMetrics:
    return 0i32
  let vhea = f.tableData(TagVhea)
  if not vhea.ok or vhea.len < 36 or vhea.offset + at + 2 > f.bytes.len:
    return 0i32
  int32(readI16(f.bytes, vhea.offset + at))

proc vheaAscender*(f: SfntFont): int32 {.fontRaises.} =
  ## Vertical ascender in font units, 0 without vhea.
  f.vheaMetric(4)

proc vheaDescender*(f: SfntFont): int32 {.fontRaises.} =
  ## Vertical descender in font units, 0 without vhea.
  f.vheaMetric(6)

proc vheaLineGap*(f: SfntFont): int32 {.fontRaises.} =
  ## Vertical line gap in font units, 0 without vhea.
  f.vheaMetric(8)

proc os2TypoMetrics*(f: SfntFont): tuple[asc, desc: int32] {.fontRaises.} =
  ## OS/2 sTypoAscender/sTypoDescender in font units, (0, 0) without
  ## an OS/2 table (mirrors skrifa `os2_vmetrics`, used for TrueType
  ## vertical phantom points).
  let os2 = f.tableData(TagOs2)
  if not os2.ok or os2.len < 72:
    return (0i32, 0i32)
  (int32(readI16(f.bytes, os2.offset + 68)),
    int32(readI16(f.bytes, os2.offset + 70)))

proc mvarDelta*(f: SfntFont, tag: uint32,
    coords: seq[float32]): int32 =
  ## MVAR metric adjustment for the tag at normalized coordinates; 0
  ## when the font has no usable MVAR data, the tag is absent, or the
  ## location is empty.
  if coords.len == 0:
    return 0i32
  for i in 0 ..< f.mvarRecords.len:
    let r {.cursor.} = f.mvarRecords[i]
    if r.tag == tag:
      return deltaFor(f.mvarStore,
        (uint32(r.outer) shl 16) or uint32(r.inner), coords)
  0i32

proc glyphOffsets(f: SfntFont): tuple[ok: bool, starts, ends: seq[int]] {.fontRaises.} =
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

proc glyphOffsetCache(f: SfntFont): LocaCache {.fontRaises.} =
  # Manually constructed faces can have no cache; keep their offsets local.
  result = f.locaCache
  if result == nil:
    result = LocaCache()
  if not result.done:
    let (ok, starts, ends) = glyphOffsets(f)
    result.ok = ok
    result.starts = starts
    result.ends = ends
    result.done = true

proc cachedGlyphOffsets*(f: SfntFont): tuple[ok: bool, starts,
    ends: seq[int]] {.fontRaises.} =
  ## Returns an owned copy of the glyph offset table.
  let cache = f.glyphOffsetCache()
  (cache.ok, cache.starts, cache.ends)

proc glyphDataRange(cache: LocaCache, gid: uint32): tuple[ok: bool, off, len: int] =
  if not cache.ok or int(gid) >= cache.starts.len:
    return (false, 0, 0)
  let s = cache.starts[int(gid)]
  let e = cache.ends[int(gid)]
  if e < s:
    return (false, 0, 0)
  (true, s, e - s)

proc glyphDataRange*(f: SfntFont, gid: uint32): tuple[ok: bool, off,
    len: int] {.fontRaises.} =
  ## Byte range of the `glyf` data for `gid`, or ok=false when the font
  ## has no glyf table or the id is out of range. Empty glyphs report
  ## len 0.
  f.glyphOffsetCache().glyphDataRange(gid)

proc glyphBoundsUnscaled*(f: SfntFont,
    gid: uint32): Option[tuple[xMin, yMin, xMax, yMax: int32]] {.fontRaises.} =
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
  some((xMin: int32(readI16(f.bytes, s + 2)),
    yMin: int32(readI16(f.bytes, s + 4)), xMax: int32(readI16(f.bytes, s + 6)),
    yMax: int32(readI16(f.bytes, s + 8))))

proc numFaces*(data: openArray[uint8]): int {.fontRaises.} =
  ## Counts faces in a font or collection.
  if data.len < 12:
    raise newException(FontError, "font too small")
  var magic = (uint32(data[0]) shl 24) or (uint32(data[1]) shl 16) or
    (uint32(data[2]) shl 8) or uint32(data[3])
  if magic == 0x74746366u32:
    if data.len < 12:
      raise newException(FontError, "font too small")
    int((uint32(data[8]) shl 24) or (uint32(data[9]) shl 16) or
      (uint32(data[10]) shl 8) or uint32(data[11]))
  else:
    1

# ---------------------------------------------------------------------------
# Outlines (glyf / CFF)
# ---------------------------------------------------------------------------

proc hasGvar*(f: SfntFont): bool =
  ## True when the font holds a gvar table.
  f.tableData(TagGvar).ok

proc gvarContextFor(f: SfntFont, coords: seq[float32]): GvarContext =
  # Builds the gvar tuning context for normalized coordinates.
  if coords.len == 0:
    return noGvarContext()
  let t = f.tableData(TagGvar)
  if not t.ok:
    return noGvarContext()
  let gt = parseGvar(f.bytes, t.offset, t.len)
  if not gt.ok:
    return noGvarContext()
  GvarContext(table: gt, coords: coords)

proc rawGlyphContours*(f: SfntFont, gid: uint32,
    coords: seq[float32] = @[]): Option[seq[TTContour]] {.fontRaises.} =
  ## File point numbering for `gid` (no implicit-midpoint
  ## materialization, no closing-point duplication): bytecode point
  ## indices address exactly these points in order, so the TrueType
  ## interpreter must build zones from here, not from the DrawOp
  ## round-tripped `glyphOutline` (which resolves implied midpoints
  ## and would shift every index past the first curve).
  let cache = f.glyphOffsetCache()
  let (ok, off, len) = cache.glyphDataRange(gid)
  if not ok or len < 10:
    return none(seq[TTContour])
  proc at(id: uint32): tuple[ok: bool, off: int,
      len: int] {.closure.} =
    cache.glyphDataRange(id)
  decodeGlyphOutlines(f.bytes, off, len, at, 0, gid,
    f.gvarContextFor(coords))

proc drawGlyf(f: SfntFont, gid: uint32,
    cb: proc(op: DrawOp) {.closure.},
    coords: seq[float32] = @[]): bool {.fontRaises.} =
  # Emits a TrueType outline with variation tuning.
  let cache = f.glyphOffsetCache()
  let (ok, off, len) = cache.glyphDataRange(gid)
  if not ok or len < 10:
    return false
  proc at(id: uint32): tuple[ok: bool, off: int, len: int] {.closure.} =
    cache.glyphDataRange(id)
  drawGlyfGlyph(f.bytes, off, len, at, cb, gid, f.gvarContextFor(coords))

proc drawCff(f: SfntFont, gid: uint32,
    cb: proc(op: DrawOp) {.closure.},
    coords: seq[float32] = @[]): bool =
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

proc drawGlyph*(f: SfntFont, gid: uint32,
    cb: proc(op: DrawOp) {.closure.},
    coords: seq[float32] = @[]): bool {.fontRaises.} =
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

proc glyphOutline*(f: SfntFont, gid: uint32,
    coords: seq[float32] = @[]): Option[GlyphOutline] =
  ## Collects `drawGlyph` into a value outline.
  var b = OutlineBuilder()
  if not b.collectInto(proc(
      cb: proc(op: DrawOp) {.closure.}): bool {.closure.} =
    fontValueOr(f.drawGlyph(gid, cb, coords), false)):
    return none(GlyphOutline)
  some(b.finish())

proc glyphBoundsComputed*(f: SfntFont,
    gid: uint32): Option[tuple[xMin, yMin, xMax, yMax: int32]] =
  ## Bounding box computed from the decoded outline. Covers composite
  ## glyphs and CFF outlines, for which the `glyf` header box is
  ## unavailable.
  let o = f.glyphOutline(gid)
  if o.isNone:
    return none(tuple[xMin, yMin, xMax, yMax: int32])
  outlineBounds(o.get)
