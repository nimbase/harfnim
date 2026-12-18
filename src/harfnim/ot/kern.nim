## TrueType `kern` and Apple extended `kerx` kerning.
##
## Supports format 0 pair kerning in both the MS (table version 0) and
## Apple (table version 1) layouts, plus static `kerx` pairs (format 0)
## and class matrices (format 2). State-machine, cross-stream, and
## tuple-variation subtables are skipped.

import std/[algorithm, options]

import ../buildmode
import ../oncecell
import ../sfnt
from ../aat/morx import MorxClassTable, parseAatLookup, classValueAt

export sfnt

type
  KernPair* = tuple[left, right: uint16, value: int32]
    ## One kerning pair with its adjustment.

  KernClassMatrix = object
    rowWidth: int
    left, right: MorxClassTable
    values: seq[int16]

  KernClasses = Box[KernClassMatrix]

  KernSubtable* = object
    ## Pair or class kerning subtable.
    horizontal*: bool
    ## True for horizontal text.
    crossStream*: bool
    ## True for cross stream kerning.
    pairs*: seq[KernPair]
    ## Sorted kerning pairs.
    leftFirst: uint32
    leftStart: seq[uint32]
    ## Pairs whose left glyph is `leftFirst + k` start at `leftStart[k]`
    ## and end at `leftStart[k + 1]`; empty when the span is too wide.
    classes: KernClasses
    ## Format 2 byte-offset lookups and their row-major matrix.

  KernData* = object
    ## Parsed kerx or kern table.
    subtables*: seq[KernSubtable]
    ## Subtables in file order.

const
  TagKern = 0x6B65726Eu32
    # kern table tag.
  TagKerx = 0x6B657278u32
    # kerx table tag.
  MaxKernLeftSpan = 16384
    # Widest left glyph range given a per-glyph start index.

proc parseKernPairs(bytes: openArray[uint8], off, count,
    tableEnd: int): seq[KernPair] =
  # Parses and sorts one pair array.
  result = @[]
  if off < 0 or count < 0 or off + count * 6 > tableEnd or
      off + count * 6 > bytes.len:
    raise newException(FontError, "short kern pair array")
  for i in 0 ..< count:
    let base = off + i * 6
    result.add((readU16(bytes, base), readU16(bytes, base + 2),
      int32(readI16(bytes, base + 4))))
  # Keep pairs sorted for binary search. Fonts store them sorted; a
  # stable merge sort keeps hostile orders at O(n log n).
  var sorted = true
  for i in 1 ..< result.len:
    if (result[i - 1].left, result[i - 1].right) >
        (result[i].left, result[i].right):
      sorted = false
      break
  if not sorted:
    result.sort(proc(a, b: KernPair): int =
      cmp((a.left, a.right), (b.left, b.right)))

proc kernSubtable(horizontal, cross: bool,
    pairs: sink seq[KernPair]): KernSubtable =
  # Builds a subtable and indexes its sorted pairs by left glyph.
  result = KernSubtable(horizontal: horizontal, crossStream: cross,
    pairs: pairs)
  let n = result.pairs.len
  if n == 0:
    return
  let first = int(result.pairs[0].left)
  let span = int(result.pairs[n - 1].left) - first + 1
  if span > MaxKernLeftSpan:
    return
  result.leftFirst = uint32(first)
  result.leftStart = newSeq[uint32](span + 1)
  var i = 0
  for k in 0 .. span:
    while i < n and int(result.pairs[i].left) < first + k:
      inc i
    result.leftStart[k] = uint32(i)

proc isEmpty*(sub: KernSubtable): bool {.inline.} =
  ## True when there are neither pairs nor a class matrix to walk.
  sub.pairs.len == 0 and sub.classes.isEmpty

when uncheckedShaping:
  # Wrapping signed overflow, not C undefined behavior, in position math.
  {.localPassC: "-fwrapv".}
  {.push checks: off.}
proc kernValueAt*(sub: KernSubtable, left, right: uint32): int32 =
  ## Looks up a pair in a class matrix or sorted pair array, zero on miss.
  if left > 0xFFFFu32 or right > 0xFFFFu32:
    return 0i32
  if not sub.classes.isEmpty:
    template c: untyped = sub.classes.unsafeGet()
    # AAT lookups hold byte offsets. Unmapped glyphs use class zero.
    let row = int(c.left.classValueAt(left, 0x10000u32).get(0u16))
    let col = int(c.right.classValueAt(right, 0x10000u32).get(0u16))
    if row mod c.rowWidth != 0 or col >= c.rowWidth or col mod 2 != 0:
      return 0i32
    let index = (row + col) div 2
    if index < c.values.len:
      return int32(c.values[index])
    return 0i32
  if sub.pairs.len == 0:
    return 0i32
  # Pairs sort by (left, right); a packed key keeps that order.
  let key = (left shl 16) or right
  var lo = 0
  var hi = sub.pairs.len
  if sub.leftStart.len > 1:
    # Only the left glyph's own pairs; `pairs` is public, so clamp.
    let k = left - sub.leftFirst
    if k >= uint32(sub.leftStart.len - 1):
      return 0i32
    lo = int(sub.leftStart[k])
    hi = min(int(sub.leftStart[k + 1]), hi)
  while lo < hi:
    let mid = (lo + hi) shr 1
    let p = (uint32(sub.pairs[mid].left) shl 16) or uint32(sub.pairs[mid].right)
    if p < key:
      lo = mid + 1
    elif p > key:
      hi = mid
    else:
      return sub.pairs[mid].value
  0i32
when uncheckedShaping:
  {.pop.}

proc parseKernTable*(bytes: openArray[uint8], off: int): KernData =
  ## Parses MS and Apple kern layouts, skipping other formats.
  if off + 4 > bytes.len:
    raise newException(FontError, "short kern header")
  let v0 = readU16(bytes, off)
  var nTables = 0
  var pos = off
  var apple = false
  if v0 == 0u16:
    nTables = int(readU16(bytes, off + 2))
    pos = off + 4
  elif v0 == 1u16:
    # Apple layout: version is 0x00010000, then a u32 table count.
    if readU16(bytes, off + 2) != 0u16:
      raise newException(FontError, "unsupported kern version")
    nTables = int(readU32(bytes, off + 4))
    pos = off + 8
    apple = true
  else:
    raise newException(FontError, "unsupported kern version")
  result = KernData(subtables: @[])
  for _ in 0 ..< nTables:
    if apple:
      if pos + 8 > bytes.len:
        break
      let length = int(readU32(bytes, pos))
      if length < 8 or pos + length > bytes.len:
        break
      let coverage = bytes[pos + 4]
      let format = bytes[pos + 5]
      let tupleIndex = readU16(bytes, pos + 6)
      if tupleIndex != 0u16 or format != 0u8:
        # TODO: tuple variations and formats 1/2/3.
        pos += length
        continue
      # Apple coverage bit 0 is inverted versus MS: 0 means horizontal.
      let horizontal = (coverage and 1u8) == 0u8
      let cross = (coverage and 2u8) != 0u8
      if pos + 16 > bytes.len:
        pos += length
        continue
      let nPairs = int(readU16(bytes, pos + 8))
      try:
        let pairs = parseKernPairs(bytes, pos + 16, nPairs, pos + length)
        result.subtables.add(kernSubtable(horizontal, cross, pairs))
      except FontError:
        discard
      pos += length
    else:
      if pos + 6 > bytes.len:
        break
      let sver = readU16(bytes, pos)
      let length = int(readU16(bytes, pos + 2))
      if length < 6 or pos + length > bytes.len:
        break
      if sver != 0u16:
        pos += length
        continue
      let format = bytes[pos + 4]
      let coverage = bytes[pos + 5]
      if format != 0u8:
        # TODO: formats 1/2/3.
        pos += length
        continue
      let horizontal = (coverage and 1u8) != 0u8
      let cross = (coverage and 4u8) != 0u8
      if pos + 14 > bytes.len:
        pos += length
        continue
      let nPairs = int(readU16(bytes, pos + 6))
      try:
        let pairs = parseKernPairs(bytes, pos + 14, nPairs, pos + length)
        result.subtables.add(kernSubtable(horizontal, cross, pairs))
      except FontError:
        discard
      pos += length

proc parseKerxClasses(bytes: openArray[uint8]): KernClasses =
  # All three offsets are relative to the start of this format 2 subtable.
  let width = readU32(bytes, 12)
  let left = readU32(bytes, 16)
  let right = readU32(bytes, 20)
  let matrix = readU32(bytes, 24)
  let offsets = [left, right, matrix]
  for offset in offsets:
    if offset < 28 or uint64(offset) >= uint64(bytes.len):
      return
  if width < 2 or width mod 2 != 0 or matrix == left or matrix == right:
    return

  let length = bytes.len
  proc limit(start: uint32): int =
    # Lookups have no length field and may occur in either order.
    result = length
    for offset in offsets:
      if offset > start:
        result = min(result, int(offset))

  let size = limit(matrix) - int(matrix)
  if uint64(width) > uint64(size):
    return
  let rows = parseAatLookup(bytes.toOpenArray(int(left), limit(left) - 1))
  let cols = parseAatLookup(bytes.toOpenArray(int(right), limit(right) - 1))
  if rows.isNone or cols.isNone:
    return
  var m = KernClassMatrix(rowWidth: int(width), left: rows.get, right: cols.get)
  # Ignore any trailing padding or incomplete row.
  m.values.setLen((size div int(width)) * int(width) div 2)
  for i in 0 ..< m.values.len:
    m.values[i] = readI16(bytes, int(matrix) + i * 2)
  result = box(move(m))

proc parseKerxTable(bytes: openArray[uint8]): KernData =
  # Versions 3 and 4 retain the version 2 pair and class layouts.
  if bytes.len < 8:
    return
  let version = readU16(bytes, 0)
  let count = readU32(bytes, 4)
  if version notin 2u16 .. 4u16 or uint64(count) > uint64((bytes.len - 8) div 12):
    return
  var pos = 8
  for i in 0 ..< int(count):
    if bytes.len - pos < 12:
      break
    let length = readU32(bytes, pos)
    if length < 12 or uint64(length) > uint64(bytes.len - pos):
      break
    let start = pos
    pos += int(length)
    let flags = bytes[start + 4]
    let horizontal = (flags and 0x80) == 0
    if length < 28 or (flags and 0x60) != 0 or
        (version == 4 and readU32(bytes, start + 8) != 0):
      continue # Short, cross-stream or tuple-variation data.
    case bytes[start + 7]
    of 0:
      let n = readU32(bytes, start + 12)
      if n > 0 and n <= (length - 28) div 6:
        let pairs = parseKernPairs(bytes, start + 28, int(n), pos)
        result.subtables.add(kernSubtable(horizontal, false, pairs))
    of 2:
      let classes = parseKerxClasses(bytes.toOpenArray(start, pos - 1))
      if not classes.isEmpty:
        result.subtables.add(KernSubtable(horizontal: horizontal, classes: classes))
    else:
      discard

proc parseKern*(f: SfntFont): Option[KernData] =
  ## Prefers supported Apple `kerx` subtables. Fonts may duplicate their
  ## adjustments in `kern` for older shapers, so never apply both.
  let kerx = f.tableData(TagKerx)
  if kerx.ok and kerx.len >= 8 and kerx.offset >= 0 and
      kerx.len <= f.bytes.len - kerx.offset:
    let data =
      parseKerxTable(f.bytes.toOpenArray(kerx.offset, kerx.offset + kerx.len - 1))
    if data.subtables.len > 0:
      return some(data)
  let (ok, off, len) = f.tableData(TagKern)
  if not ok or len < 4:
    return none(KernData)
  try:
    some(parseKernTable(f.bytes, off))
  except FontError:
    none(KernData)
