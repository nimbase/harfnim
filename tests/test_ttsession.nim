## TT session tests: reconfigure + per-glyph hinting on a synthetic
## hinted font, policy selection, dropout mapping, composites, and a
## Helvetica smoke test (macOS system font, skipped when absent).
##
## The synthetic font (upem 1000, 3 glyphs) carries fpgm (FDEF 0 =
## add 2), prep (WCVTP + SCANCTRL + optional tails), cvt, gasp, and a
## square glyph whose program runs MDAP/SHPIX/CALL so every stage is
## observable: prep CVT writes, INSTCTRL persistence, point motion,
## dropout and cross-program calls.

import std/unittest
import std/os
import std/options
import std/strutils

import harfnim
import harfnim/sfnt

proc putU16(s: var seq[uint8], v: uint16) =
  s.add(uint8(v shr 8))
  s.add(uint8(v and 0xFF))

proc putI16(s: var seq[uint8], v: int16) =
  putU16(s, cast[uint16](v))

proc putU32(s: var seq[uint8], v: uint32) =
  s.add(uint8(v shr 24))
  s.add(uint8((v shr 16) and 0xFF))
  s.add(uint8((v shr 8) and 0xFF))
  s.add(uint8(v and 0xFF))

proc pad4(s: var seq[uint8]) =
  while s.len mod 4 != 0:
    s.add(0)

proc dirFont(tables: seq[(string, seq[uint8])]): seq[uint8] =
  result = @[]
  result.putU32(0x00010000u32)
  result.putU16(uint16(tables.len))
  # Correct binary-search parameters (max power of 2 <= n).
  var maxPow = 1
  while maxPow * 2 <= tables.len:
    maxPow *= 2
  var entrySel = 0
  var tmp = maxPow
  while tmp > 1:
    tmp = tmp div 2
    inc entrySel
  result.putU16(uint16(maxPow * 16))
  result.putU16(uint16(entrySel))
  result.putU16(uint16(tables.len * 16 - maxPow * 16))
  var off = 12 + tables.len * 16
  for (name, data) in tables:
    for c in name:
      result.add(uint8(c))
    result.putU32(0u32)
    result.putU32(uint32(off))
    var padded = (data.len + 3) and not 3
    result.putU32(uint32(padded))
    off += padded
  for (_, data) in tables:
    result.add(data)
    result.pad4()

const squareProgram =
  @[byte 0xB0, 0, 0x2F, 0xB0, 1, 0xB0, 64, 0x38, 0xB0, 10, 0xB0, 0, 0x2B, 0x21]

proc squareGlyph(code: openArray[uint8]): seq[uint8] =
  ## (0,0)-(400,0)-(400,500)-(0,500) with the supplied glyph program.
  result = @[]
  result.putU16(1u16)
  result.putI16(0i16)
  result.putI16(0i16)
  result.putI16(400i16)
  result.putI16(500i16)
  result.putU16(3u16)
  result.putU16(uint16(code.len))
  result.add(code)
  for _ in 0 ..< 4:
    result.add(1u8)
  for v in [0i16, 400i16, 0i16, -400i16]:
    result.putI16(v)
  for v in [0i16, 0i16, 500i16, 0i16]:
    result.putI16(v)

proc compositeGlyph(roundOffset: bool): seq[uint8] =
  ## gid 1 offset by (100, 0).
  result = @[]
  result.putU16(0xFFFFu16)
  result.putI16(100i16)
  result.putI16(0i16)
  result.putI16(500i16)
  result.putI16(500i16)
  let flags = if roundOffset: 0x0006u16 else: 0x0002u16
  result.putU16(flags)
  result.putU16(1u16)
  result.add(100u8)
  result.add(0u8)

proc squareCmap(): seq[uint8] =
  # Map A and o to the square for the autohinter's Latin blue zones and stem widths.
  result.putU16(0)
  result.putU16(1)
  result.putU16(3)
  result.putU16(10)
  result.putU32(12)
  result.putU16(12)
  result.putU16(0)
  result.putU32(40)
  result.putU32(0)
  result.putU32(2)
  for ch in ['A', 'o']:
    result.putU32(uint32(ch))
    result.putU32(uint32(ch))
    result.putU32(1)

proc buildHintedFont(
    prepTail: seq[uint8] = @[],
    gaspFlags: uint16 = 0x0003u16,
    withBytecode = true,
    glyphCode = squareProgram,
    roundCompositeOffset = false,
): seq[uint8] =
  var head = newSeq[uint8]()
  head.putU32(0x00010000u32)
  head.putU32(0u32)
  head.putU32(0u32)
  head.putU32(0x5F0F3CF5u32)
  head.putU16(0u16)
  head.putU16(1000u16)
  for _ in 0 ..< 4:
    head.putU32(0u32)
  for _ in 0 ..< 4:
    head.putI16(0i16)
  head.putU16(0u16)
  head.putU16(0u16)
  head.putI16(0i16)
  head.putI16(0i16)
  head.putU16(0u16)
  var hhea = newSeq[uint8]()
  hhea.putU32(0x00010000u32)
  hhea.putI16(800i16)
  hhea.putI16(-200i16)
  hhea.putI16(0i16)
  hhea.putU16(600u16)
  for _ in 0 ..< 11:
    hhea.putI16(0i16)
  hhea.putU16(2u16)
  var maxp = newSeq[uint8]()
  maxp.putU32(0x00010000u32)
  maxp.putU16(3u16)
  for v in [
    4u16, 1u16, 4u16, 1u16, 2u16, 8u16, 8u16, 4u16, 2u16, 64u16, 128u16, 2u16, 1u16
  ]:
    maxp.putU16(v)
  var hmtx = newSeq[uint8]()
  hmtx.putU16(500u16)
  hmtx.putI16(0i16)
  hmtx.putU16(600u16)
  hmtx.putI16(10i16)
  hmtx.putI16(10i16)
  var os2 = newSeq[uint8](78)
  os2[68] = 0x02u8
  os2[69] = 0xEEu8
  os2[70] = 0xFFu8
  os2[71] = 0x06u8
  var loca = newSeq[uint8]()
  var glyf = newSeq[uint8]()
  let g0: seq[uint8] = @[]
  let g1 = squareGlyph(glyphCode)
  let g2 = compositeGlyph(roundCompositeOffset)
  var off = 0
  for g in [g0, g1, g2]:
    loca.putU16(uint16(off div 2))
    glyf.add(g)
    while glyf.len mod 2 != 0:
      glyf.add(0u8)
    off = glyf.len
  loca.putU16(uint16(off div 2))
  let fpgm = @[byte 0xB0, 0, 0x2C, 0xB0, 2, 0x60, 0x2D]
  var prep = @[byte 0xB0, 0, 0xB0, 128, 0x44, 0xB8, 0x01, 0xFF, 0x85]
  prep.add(prepTail)
  var cvt = newSeq[uint8]()
  for v in [10i16, 20i16, 30i16, 40i16]:
    cvt.putI16(v)
  var gasp = newSeq[uint8]()
  gasp.putU16(0u16)
  gasp.putU16(1u16)
  gasp.putU16(0xFFFFu16)
  gasp.putU16(gaspFlags)
  var tables: seq[(string, seq[uint8])] = @[
    ("head", head),
    ("hhea", hhea),
    ("maxp", maxp),
    ("hmtx", hmtx),
    ("OS/2", os2),
    ("cmap", squareCmap()),
    ("loca", loca),
    ("glyf", glyf),
    ("cvt ", cvt),
    ("gasp", gasp),
  ]
  if withBytecode:
    tables.add(("fpgm", fpgm))
    tables.add(("prep", prep))
  dirFont(tables)

proc shaperFor(data: seq[uint8]): ShaperFont =
  newShaperFont(parseFont(data))

test "interpreter hints the square at 20px":
  let f = shaperFor(buildHintedFont(@[byte 0xB0, 4, 0xB0, 3, 0x8E]))
  let r = hintGlyphTT(f, 1, 20.0, smoothTarget(smNormal))
  check r.status == tsOk
  check not r.isComposite
  check r.dropout == tdSimpleWithStubs
  check r.contours.len == 1
  let pts = r.contours[0].pts
  check pts.len == 4
  # MDAP1 leaves p0; SHPIX moves p1 by 64 (backward compat off via
  # INSTCTRL sel 3); CALL/POP balances the fpgm call.
  check (pts[0].x, pts[0].y) == (0i32, 0i32)
  check (pts[1].x, pts[1].y) == (576i32, 0i32)
  check (pts[2].x, pts[2].y) == (512i32, 640i32)
  check (pts[3].x, pts[3].y) == (0i32, 640i32)
  check pts[0].onCurve

test "prep persists cvt writes and instruct control":
  let f = shaperFor(buildHintedFont(@[byte 0xB0, 4, 0xB0, 3, 0x8E]))
  let sess = getSession(f, cachedTables(f)[1], 20.0, smoothTarget(smNormal))
  check sess.valid
  # WCVTP wrote raw pixels; other entries are scaled 26.6.
  check sess.cvt.vals[0] == 128
  check sess.cvt.vals[1] == 26
  check (sess.retained.instructControl and 4) != 0

test "older interpreter sessions are evicted":
  let font = shaperFor(buildHintedFont())
  let tables = cachedTables(font)[1]
  let target = smoothTarget(smLight)
  let first = getSession(font, tables, 20.0, target)
  check first == getSession(font, tables, 20.0, target)
  for i in 21 .. 52:
    discard getSession(font, tables, float64(i), target)
  check first != getSession(font, tables, 20.0, target)

test "clearing hint caches starts a fresh interpreter session":
  let font = shaperFor(buildHintedFont())
  let target = smoothTarget(smLight)
  let first = getSession(font, cachedTables(font)[1], 20.0, target)
  clearThreadHintCaches()
  clearThreadHintCaches()
  let fresh = getSession(font, cachedTables(font)[1], 20.0, target)
  check first != fresh
  check fresh == getSession(font, cachedTables(font)[1], 20.0, target)

test "backward compat suppresses the shift without instctrl":
  let f = shaperFor(buildHintedFont())
  let r = hintGlyphTT(f, 1, 20.0, smoothTarget(smNormal))
  check r.status == tsOk
  # SHPIX is gated in backward-compat grayscale mode: p1 unmoved.
  check r.contours[0].pts[1].x == 512

test "empty glyph is ok with no contours":
  let f = shaperFor(buildHintedFont(@[byte 0xB0, 4, 0xB0, 3, 0x8E]))
  let r = hintGlyphTT(f, 0, 20.0, smoothTarget(smNormal))
  check r.status == tsOk
  check r.contours.len == 0

test "composite glyph expands with hinted components":
  let f = shaperFor(buildHintedFont(@[byte 0xB0, 4, 0xB0, 3, 0x8E]))
  let r = hintGlyphTT(f, 2, 20.0, smoothTarget(smNormal))
  check r.status == tsOk
  check r.isComposite
  check r.contours.len == 1
  let pts = r.contours[0].pts
  check pts.len == 4
  # Square shifted by fixedMul(100 units) = 128 device 26.6, with the
  # component's own SHPIX (+64 on p1) applied before assembly.
  check (pts[0].x, pts[0].y) == (128i32, 0i32)
  check (pts[1].x, pts[1].y) == (704i32, 0i32)
  check (pts[2].x, pts[2].y) == (640i32, 640i32)
  check (pts[3].x, pts[3].y) == (128i32, 640i32)

test "font without bytecode reports none":
  let f = shaperFor(buildHintedFont(withBytecode = false))
  let r = hintGlyphTT(f, 1, 20.0, smoothTarget(smNormal))
  check r.status == tsNone

test "gasp without gridfit disables hinting":
  let f = shaperFor(buildHintedFont(@[byte 0xB0, 4, 0xB0, 3, 0x8E], gaspFlags = 0u16))
  let r = hintGlyphTT(f, 1, 20.0, smoothTarget(smNormal))
  check r.status == tsOff

test "gasp grid-fit bit alone keeps hinting on":
  # GASP_GRIDFIT is 0x0001 and GASP_DOGRAY 0x0002; a range with only
  # DOGRAY set turns hinting off.
  let fit =
    shaperFor(buildHintedFont(@[byte 0xB0, 4, 0xB0, 3, 0x8E], gaspFlags = 0x0001u16))
  check hintGlyphTT(fit, 1, 20.0, smoothTarget(smNormal)).status == tsOk
  let gray =
    shaperFor(buildHintedFont(@[byte 0xB0, 4, 0xB0, 3, 0x8E], gaspFlags = 0x0002u16))
  check hintGlyphTT(gray, 1, 20.0, smoothTarget(smNormal)).status == tsOff

test "prep instctrl bit 0 disables hinting":
  let f = shaperFor(buildHintedFont(@[byte 0xB0, 1, 0xB0, 1, 0x8E]))
  let r = hintGlyphTT(f, 1, 20.0, smoothTarget(smNormal))
  check r.status == tsOff

test "scantype selects the dropout mode":
  let f = shaperFor(buildHintedFont(@[byte 0xB0, 4, 0xB0, 3, 0x8E, 0xB0, 5, 0x8D]))
  let r = hintGlyphTT(f, 1, 20.0, smoothTarget(smNormal))
  check r.status == tsOk
  check r.dropout == tdSmart

test "dropout mapping matches freetype":
  check dropoutFromScan(false, 0) == tdIgnore
  check dropoutFromScan(true, 0) == tdSimpleWithStubs
  check dropoutFromScan(true, 1) == tdSimple
  check dropoutFromScan(true, 4) == tdSmartWithStubs
  check dropoutFromScan(true, 5) == tdSmart
  check dropoutFromScan(true, 2) == tdIgnore
  check dropoutFromScan(true, 7) == tdIgnore

test "helvetica smoke: interpreter moves real points":
  const path = "/System/Library/Fonts/Helvetica.ttc"
  if not fileExists(path):
    echo "skip: no system Helvetica"
  else:
    let s = readFile(path)
    var data = newSeq[uint8](s.len)
    for i in 0 ..< s.len:
      data[i] = uint8(s[i])
    let f = newShaperFont(parseFont(data, 0))
    var moved = 0
    var ran = 0
    for gid in 1u32 .. 60u32:
      let r = hintGlyphTT(f, gid, 20.0, smoothTarget(smNormal))
      if r.status == tsOk and r.contours.len > 0:
        inc ran
        # Rebuild unhinted zone and compare: any difference counts.
        let go = f.glyphOutline(newGlyphId(gid))
        if go.isSome and go.get.contours.len == r.contours.len:
          let sc = newScale(20.0f, int32(f.unitsPerEm), false, smoothTarget(smNormal))
          var same = true
          for ci, c in go.get.contours:
            if c.points.len != r.contours[ci].pts.len:
              continue
            for k, p in c.points:
              let ux = fixedMul(p.x, sc.xScale)
              let uy = fixedMul(p.y, sc.xScale)
              if r.contours[ci].pts[k].x != ux or r.contours[ci].pts[k].y != uy:
                same = false
          if not same:
            inc moved
    echo "helvetica: hinted=", ran, " moved=", moved
    check ran > 0

test "courier new smoke: near-orthogonal moves match freetype":
  # Courier New 'W' runs MDRPs whose freedom and projection vectors
  # are nearly orthogonal (F_dot_P ~ +-5300). FreeType 2.15 skips
  # those moves; harfnim used to pull the middle vertex down to y=65.
  # References are Homebrew FreeType 2.15.0 (v40, TARGET_MONO) on the
  # macOS 15 Courier New build, which the size check pins.
  const path = "/System/Library/Fonts/Supplemental/Courier New.ttf"
  if not fileExists(path) or getFileSize(path) != 684624:
    echo "skip: no matching system Courier New"
  else:
    let s = readFile(path)
    var data = newSeq[uint8](s.len)
    for i in 0 ..< s.len:
      data[i] = uint8(s[i])
    let f = newShaperFont(parseFont(data, 0))
    let gid = f.nominalGlyph(uint32('W')).get.value
    const want = [
      (9.0, "279,0 171,0 160,192 149,0 41,0 -2,320 0,320 0,320 0,338 " &
        "0,352 0,366 0,384 0,384 128,384 128,384 128,366 128,352 " &
        "128,338 128,320 128,320 62,320 96,64 128,256 192,256 224,64 " &
        "258,320 192,320 192,320 192,338 192,352 192,366 192,384 " &
        "192,384 320,384 320,384 320,366 320,352 320,338 320,320 " &
        "320,320 321,320"),
      (13.0, "410,0 295,0 288,320 281,0 166,0 127,448 64,448 64,448 " &
        "64,466 64,480 64,494 64,512 64,512 256,512 256,512 256,494 " &
        "256,480 256,466 256,448 256,448 191,448 224,64 256,320 " &
        "320,320 352,64 385,448 320,448 320,448 320,466 320,480 " &
        "320,494 320,512 320,512 512,512 512,512 512,494 512,480 " &
        "512,466 512,448 512,448 448,448")]
    for (size, pts) in want:
      let r = hintGlyphTT(f, gid, size, monoTarget())
      check r.status == tsOk
      var got: seq[string] = @[]
      for c in r.contours:
        for p in c.pts:
          got.add $p.x & "," & $p.y
      check got.join(" ") == pts

# ------------------------------------------------------------------
# drawHintedGlyph: engine dispatch, fallbacks and contour emission.
# ------------------------------------------------------------------

proc collectOps(
    f: ShaperFont,
    gid: uint32,
    ppem: float64,
    engine = heAuto,
    target = smoothTarget(smLight),
): tuple[outcome: HintOutcome, ops: seq[DrawOp]] =
  var ops: seq[DrawOp]
  let o = drawHintedGlyph(
    f,
    newGlyphId(gid),
    ppem,
    proc(op: DrawOp) =
      ops.add(op),
    target,
    engine,
  )
  (o, ops)

proc endPoints(ops: seq[DrawOp]): seq[DrawPoint] =
  for op in ops:
    case op.kind
    of moveTo, lineTo:
      result.add(op.to)
    of quadraticTo:
      result.add(op.qTo)
    of cubicTo:
      result.add(op.cTo)
    of closePath:
      discard

proc cbox(ops: seq[DrawOp]): tuple[xMin, yMin, xMax, yMax: int32] =
  ## Control box: every point, off-curve included (FT_Outline_Get_CBox).
  result = (int32.high, int32.high, int32.low, int32.low)
  var pts: seq[DrawPoint]
  for op in ops:
    case op.kind
    of moveTo, lineTo:
      pts.add(op.to)
    of quadraticTo:
      pts.add([op.qCtrl, op.qTo])
    of cubicTo:
      pts.add([op.c1, op.c2, op.cTo])
    of closePath:
      discard
  for p in pts:
    result.xMin = min(result.xMin, p.x)
    result.yMin = min(result.yMin, p.y)
    result.xMax = max(result.xMax, p.x)
    result.yMax = max(result.yMax, p.y)

test "TrueType contour emission resolves implied points":
  var ops: seq[DrawOp]
  let sink = proc(op: DrawOp) =
    ops.add(op)
  emitTrueTypeContour(
    [
      (0i32, 0i32, true),
      (64i32, 128i32, false),
      (128i32, 128i32, false),
      (192i32, 0i32, true),
    ],
    sink,
  )
  check ops ==
    @[
      DrawOp(kind: moveTo, to: (0i32, 0i32)),
      DrawOp(kind: quadraticTo, qCtrl: (64i32, 128i32), qTo: (96i32, 128i32)),
      DrawOp(kind: quadraticTo, qCtrl: (128i32, 128i32), qTo: (192i32, 0i32)),
      DrawOp(kind: closePath),
    ]
  ops.setLen(0)
  # Off-curve start with an on-curve last point starts at the last.
  emitTrueTypeContour(
    [(0i32, 64i32, false), (64i32, 0i32, true), (64i32, 64i32, true)], sink
  )
  check ops ==
    @[
      DrawOp(kind: moveTo, to: (64i32, 64i32)),
      DrawOp(kind: quadraticTo, qCtrl: (0i32, 64i32), qTo: (64i32, 0i32)),
      DrawOp(kind: closePath),
    ]
  ops.setLen(0)
  # All off-curve: start at the first/last midpoint and close on it.
  emitTrueTypeContour(
    [(0i32, 0i32, false), (128i32, 0i32, false), (128i32, 128i32, false)], sink
  )
  check ops.len == 5
  check ops[0] == DrawOp(kind: moveTo, to: (64i32, 64i32))
  check ops[3] == DrawOp(
    kind: quadraticTo, qCtrl: (128i32, 128i32), qTo: (64i32, 64i32)
  )
  ops.setLen(0)
  emitTrueTypeContour(newSeq[tuple[x, y: int32, onCurve: bool]](), sink)
  check ops.len == 0

test "drawHintedGlyph runs bytecode when the font has it":
  let f = shaperFor(buildHintedFont(@[byte 0xB0, 4, 0xB0, 3, 0x8E]))
  let (o, ops) = collectOps(f, 1, 20.0, target = smoothTarget(smNormal))
  check o == hoInterpreter
  check endPoints(ops) ==
    @[(0i32, 0i32), (576i32, 0i32), (512i32, 640i32), (0i32, 640i32)]
  check ops[^1].kind == closePath

test "full smooth hinting runs horizontal and vertical glyph instructions":
  let gridFit = @[
    byte 0x01, 0xB0, 1, 0x2F, 0xB0, 2, 0x2F, # SVTCA[x], MDAP the right edge
    0x00, 0xB0, 2, 0x2F, 0xB0, 3, 0x2F, # SVTCA[y], MDAP the top edge
  ]
  for compatibility in [newSeq[uint8](), @[byte 0xB1, 0, 3, 0x8E]]:
    # Neither the prep nor the glyph program opts out of legacy compatibility.
    let f = shaperFor(buildHintedFont(glyphCode = compatibility & gridFit))
    let advance = f.hAdvance(newGlyphId(1))
    let plain = collectOps(f, 1, 19.0, engine = heNone)
    let light = collectOps(f, 1, 19.0, target = smoothTarget(smLight))
    let normal = collectOps(f, 1, 19.0, target = smoothTarget(smNormal))
    let full = collectOps(f, 1, 19.0, target = smoothTarget(smFull))
    let preserve = collectOps(f, 1, 19.0, target = smoothTarget(smFull, preserve = true))
    check cbox(plain.ops) == (0i32, 0i32, 486i32, 608i32)
    check light.outcome == hoInterpreter
    check cbox(light.ops) == (0i32, 0i32, 486i32, 640i32)
    check normal == light
    check preserve == light
    check full.outcome == hoInterpreter
    check cbox(full.ops) == (0i32, 0i32, 512i32, 640i32)
    check f.hAdvance(newGlyphId(1)) == advance

test "full smooth hinting rounds requested horizontal component offsets":
  let f = shaperFor(buildHintedFont(roundCompositeOffset = true))
  let light = collectOps(f, 2, 15.0, target = smoothTarget(smLight))
  let full = collectOps(f, 2, 15.0, target = smoothTarget(smFull))
  check light.outcome == hoInterpreter
  check full.outcome == hoInterpreter
  check cbox(light.ops).xMin == 96
  check cbox(full.ops).xMin == 128

test "full smooth hinting respects gasp and prep fallback":
  let disabled = [
    buildHintedFont(gaspFlags = gaspDogray),
    buildHintedFont(prepTail = @[byte 0xB1, 1, 1, 0x8E]),
  ]
  for data in disabled:
    let f = shaperFor(data)
    let plain = collectOps(f, 1, 19.0, engine = heNone)
    let full = collectOps(f, 1, 19.0, target = smoothTarget(smFull))
    check full == plain

test "full automatic hinting moves edges in both axes":
  let f = shaperFor(buildHintedFont(withBytecode = false, glyphCode = @[]))
  let plain = collectOps(f, 1, 19.0, engine = heNone)
  let light = collectOps(f, 1, 19.0)
  let full = collectOps(f, 1, 19.0, target = smoothTarget(smFull))
  check light.outcome == hoAutohint
  check full.outcome == hoAutohint
  check cbox(light.ops).xMax == cbox(plain.ops).xMax
  check cbox(full.ops).xMax != cbox(plain.ops).xMax
  check cbox(full.ops).yMax != cbox(plain.ops).yMax

test "drawHintedGlyph scales unhinted outlines to 26.6":
  let f = shaperFor(buildHintedFont())
  let (o, ops) = collectOps(f, 1, 20.0, engine = heNone)
  check o == hoUnhinted
  check cbox(ops) == (0i32, 0i32, 512i32, 640i32)

test "drawHintedGlyph honours gasp and missing bytecode":
  let off = shaperFor(buildHintedFont(gaspFlags = 0))
  check collectOps(off, 1, 20.0).outcome == hoUnhinted
  let plain = shaperFor(buildHintedFont(withBytecode = false))
  check collectOps(plain, 1, 20.0, engine = heInterpreter).outcome == hoUnhinted
  let auto = collectOps(plain, 1, 20.0)
  check auto.outcome in {hoAutohint, hoUnhinted}
  check cbox(auto.ops).xMax > 0

test "drawHintedGlyph rejects unusable pixel sizes":
  let f = shaperFor(buildHintedFont())
  for ppem in [0.0, -3.0, NaN, Inf, maxHintPpem * 2.0]:
    let (o, ops) = collectOps(f, 1, ppem)
    check o == hoMissing
    check not o.drawn
    check ops.len == 0
  check collectOps(f, 1, maxHintPpem, engine = heNone).outcome == hoUnhinted

test "drawHintedGlyph reports no emitted outline for empty and missing glyphs":
  let f = shaperFor(buildHintedFont())
  for engine in HintEngine:
    for gid in [0u32, uint32.high]:
      let (outcome, ops) = collectOps(f, gid, 20.0, engine)
      check outcome == hoMissing
      check not outcome.drawn
      check ops.len == 0

test "helvetica smoke: light hinting fits only the vertical axis":
  # Both hinters match FreeType 2.15 cboxes for these glyphs at 13px
  # (FT_LOAD_TARGET_LIGHT with NO_AUTOHINT or FORCE_AUTOHINT).
  const path = "/System/Library/Fonts/Helvetica.ttc"
  if not fileExists(path):
    echo "skip: no system Helvetica"
  else:
    let s = readFile(path)
    var data = newSeq[uint8](s.len)
    for i in 0 ..< s.len:
      data[i] = uint8(s[i])
    let f = newShaperFont(parseFont(data, 0))
    for ch in "Hxo&g":
      let gid = f.nominalGlyph(uint32(ch)).get.value
      let raw = collectOps(f, gid, 13.0, engine = heNone)
      check raw.outcome == hoUnhinted
      let rb = cbox(raw.ops)
      for engine in [heAuto, heAutohint]:
        let h = collectOps(f, gid, 13.0, engine = engine)
        check h.outcome == (if engine == heAuto: hoInterpreter else: hoAutohint)
        let hb = cbox(h.ops)
        check hb.xMin == rb.xMin
        check hb.xMax == rb.xMax
        check hb.yMax mod 64 == 0
        check hb.yMin mod 64 == 0

test "helvetica smoke: full hinting fits both axes":
  # Matches FreeType's v35 grayscale interpreter point for point for
  # these glyphs (FT_LOAD_TARGET_NORMAL, interpreter-version 35).
  const path = "/System/Library/Fonts/Helvetica.ttc"
  if not fileExists(path):
    echo "skip: no system Helvetica"
  else:
    let s = readFile(path)
    var data = newSeq[uint8](s.len)
    for i in 0 ..< s.len:
      data[i] = uint8(s[i])
    let f = newShaperFont(parseFont(data, 0))
    let gid = f.nominalGlyph(uint32('H')).get.value
    for size in [11.0, 13.0, 16.0]:
      let full = collectOps(f, gid, size, target = smoothTarget(smFull))
      check full.outcome == hoInterpreter
      var offGrid = 0
      for p in endPoints(full.ops):
        if p.x mod 64 != 0 or p.y mod 64 != 0:
          inc offGrid
      check offGrid == 0
      let light = collectOps(f, gid, size)
      var lightOffGridX = 0
      for p in endPoints(light.ops):
        check p.y mod 64 == 0
        if p.x mod 64 != 0:
          inc lightOffGridX
      check lightOffGridX > 0

proc hintOnThread(
    args: tuple[data: seq[uint8], expected: seq[DrawOp], ok: ptr bool]
) {.thread.} =
  # Each thread owns its font; the hint caches are per thread. The cast
  # covers only the draw callback type, which carries no gcsafe effect.
  {.cast(gcsafe).}:
    defer:
      clearThreadHintCaches()
    let f = newShaperFont(parseFont(args.data))
    var same = true
    for _ in 0 ..< 50:
      var ops: seq[DrawOp]
      let o = drawHintedGlyph(
        f,
        newGlyphId(1),
        20.0,
        proc(op: DrawOp) =
          ops.add(op),
        smoothTarget(smNormal),
      )
      if o != hoInterpreter or ops != args.expected:
        same = false
    args.ok[] = same

test "drawHintedGlyph hints on several threads at once":
  let data = buildHintedFont(@[byte 0xB0, 4, 0xB0, 3, 0x8E])
  let expected =
    collectOps(shaperFor(data), 1, 20.0, target = smoothTarget(smNormal)).ops
  var
    workers:
      array[4, Thread[tuple[data: seq[uint8], expected: seq[DrawOp], ok: ptr bool]]]
    results: array[4, bool]
  for i in 0 ..< workers.len:
    createThread(workers[i], hintOnThread, (data, expected, addr results[i]))
  joinThreads(workers)
  for r in results:
    check r
