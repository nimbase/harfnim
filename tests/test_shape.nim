import std/options
import harfnim

when defined(nimony):
  import std/[assertions, syncio]
  {.pragma: fontRaises, raises: FontErrorRef.}

  template test(name: string, body: untyped) =
    try:
      body
      echo "[OK] ", name
    except FontErrorRef as error:
      quit name & ": " & error.msg

  template check(cond: bool) =
    assert cond

  template require(cond: bool) =
    assert cond

else:
  import std/unittest
  {.pragma: fontRaises.}
  template assert(cond: bool) =
    doAssert cond

proc putU16(s: var seq[uint8], v: uint16) =
  s.add(uint8(v shr 8))
  s.add(uint8(v and 0xFFu16))

proc putI16(s: var seq[uint8], v: int16) =
  s.putU16(cast[uint16](v))

proc putU32(s: var seq[uint8], v: uint32) =
  s.putU16(uint16(v shr 16))
  s.putU16(uint16(v and 0xFFFFu32))

proc putTag(s: var seq[uint8], t: string) =
  for c in t:
    s.add(uint8(c))

proc pad4(s: var seq[uint8]) =
  while s.len mod 4 != 0:
    s.add(0u8)

proc putU16At(s: var seq[uint8], pos: int, v: uint16) =
  assert pos >= 0 and pos + 2 <= s.len
  s[pos] = uint8(v shr 8)
  s[pos + 1] = uint8(v and 0xFFu16)

proc buildCmapSingle(): seq[uint8] =
  result = @[]
  result.putU16(0u16)
  result.putU16(1u16)
  result.putU16(3u16)
  result.putU16(1u16)
  result.putU32(12u32)
  result.putU16(4u16)
  result.putU16(32u16)
  result.putU16(0u16)
  result.putU16(4u16)
  result.putU16(4u16)
  result.putU16(1u16)
  result.putU16(0u16)
  result.putU16(0x43u16)
  result.putU16(0xFFFFu16)
  result.putU16(0u16)
  result.putU16(0x41u16)
  result.putU16(0xFFFFu16)
  result.putI16(-64i16)
  result.putI16(1i16)
  result.putU16(0u16)
  result.putU16(0u16)

proc buildCmap12(mappings: openArray[tuple[codepoint, glyph: uint32]]): seq[uint8] =
  result = @[]
  result.putU16(0u16)
  result.putU16(1u16)
  result.putU16(3u16)
  result.putU16(10u16)
  result.putU32(12u32)
  result.putU16(12u16)
  result.putU16(0u16)
  result.putU32(uint32(16 + mappings.len * 12))
  result.putU32(0u32)
  result.putU32(uint32(mappings.len))
  for (codepoint, glyph) in mappings:
    result.putU32(codepoint)
    result.putU32(codepoint)
    result.putU32(glyph)

proc buildFontRaw(tables: seq[tuple[name: string, data: seq[uint8]]]): seq[uint8] =
  result = @[]
  result.putU32(0x00010000u32)
  result.putU16(uint16(tables.len))
  result.putU16(64u16)
  result.putU16(2u16)
  result.putU16(48u16)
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
    for value in data:
      result.add(value)
    result.pad4()

proc baseTables(
    cmap: seq[uint8], advances: openArray[uint16] = [500'u16, 600'u16]
): seq[tuple[name: string, data: seq[uint8]]] =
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
  hhea.putU16(uint16(advances.len))
  var maxp = newSeq[uint8]()
  maxp.putU32(0x00005000u32)
  maxp.putU16(12u16)
  var hmtx = newSeq[uint8]()
  for i, advance in advances:
    hmtx.putU16(advance)
    hmtx.putI16(if i == 0: 0i16 else: 10i16)
  var loca = @[0u8, 0u8, 0u8, 0u8]
  @[
    (name: "head", data: head),
    (name: "hhea", data: hhea),
    (name: "maxp", data: maxp),
    (name: "hmtx", data: hmtx),
    (name: "cmap", data: cmap),
    (name: "loca", data: loca),
  ]

proc coverageBytes(glyphs: seq[uint16]): seq[uint8] =
  result = @[]
  result.putU16(1u16)
  result.putU16(uint16(glyphs.len))
  for g in glyphs:
    result.putU16(g)

proc buildGsubSingleMap(covGlyph, substitute: uint16): seq[uint8] =
  var sub = newSeq[uint8]()
  sub.putU16(2u16)
  sub.putU16(8u16)
  sub.putU16(1u16)
  sub.putU16(substitute)
  for b in coverageBytes(@[covGlyph]):
    sub.add(b)
  result = @[]
  result.putU32(0x00010000u32)
  result.putU16(10u16)
  result.putU16(30u16)
  result.putU16(44u16)
  result.putU16(1u16)
  result.putTag("latn")
  result.putU16(8u16)
  result.putU16(4u16)
  result.putU16(0u16)
  result.putU16(0u16)
  result.putU16(0xFFFFu16)
  result.putU16(1u16)
  result.putU16(0u16)
  result.putU16(1u16)
  result.putTag("smcp")
  result.putU16(8u16)
  result.putU16(0u16)
  result.putU16(1u16)
  result.putU16(0u16)
  result.putU16(1u16)
  result.putU16(4u16)
  result.putU16(1u16)
  result.putU16(0u16)
  result.putU16(1u16)
  result.putU16(8u16)
  for b in sub:
    result.add(b)

proc buildPairSet(second: uint16, kern: int16): seq[uint8] =
  result = @[]
  result.putU16(1u16)
  result.putU16(second)
  result.putI16(kern)

proc buildGposKern(first, second: uint16, kern: int16): seq[uint8] =
  var pairSet = buildPairSet(second, kern)
  var sub = newSeq[uint8]()
  sub.putU16(1u16)
  let covPos = sub.len
  sub.putU16(0u16)
  sub.putU16(0x0004u16)
  sub.putU16(0u16)
  sub.putU16(1u16)
  let setPos = sub.len
  sub.putU16(0u16)
  let covOff = sub.len
  for b in coverageBytes(@[first]):
    sub.add(b)
  sub.putU16At(covPos, uint16(covOff))
  let setOff = sub.len
  sub.putU16At(setPos, uint16(setOff))
  for b in pairSet:
    sub.add(b)
  result = @[]
  result.putU32(0x00010000u32)
  result.putU16(10u16)
  result.putU16(30u16)
  result.putU16(44u16)
  result.putU16(1u16)
  result.putTag("latn")
  result.putU16(8u16)
  result.putU16(4u16)
  result.putU16(0u16)
  result.putU16(0u16)
  result.putU16(0xFFFFu16)
  result.putU16(1u16)
  result.putU16(0u16)
  result.putU16(1u16)
  result.putTag("kern")
  result.putU16(8u16)
  result.putU16(0u16)
  result.putU16(1u16)
  result.putU16(0u16)
  result.putU16(1u16)
  result.putU16(4u16)
  result.putU16(2u16)
  result.putU16(0u16)
  result.putU16(1u16)
  result.putU16(8u16)
  for b in sub:
    result.add(b)

proc fontWith(gsub, gpos: seq[uint8]): seq[uint8] =
  var tables = baseTables(buildCmapSingle())
  if gsub.len > 0:
    tables.add((name: "GSUB", data: gsub))
  if gpos.len > 0:
    tables.add((name: "GPOS", data: gpos))
  buildFontRaw(tables)

proc shapeText(
    fontBytes: seq[uint8], text: string, feats: seq[Feature]
): tuple[gids: seq[uint32], pos: seq[tuple[xAdv, xOff, yAdv, yOff: int32]]] {.
    fontRaises
.} =
  let f = parseFont(fontBytes)
  let sf = newShaperFont(f)
  var b = newBuffer()
  b.pushStr(text)
  sf.shape(b, feats)
  var gids: seq[uint32] = @[]
  var pos: seq[tuple[xAdv, xOff, yAdv, yOff: int32]] = @[]
  for i in 0 ..< b.len:
    gids.add(b.info[i].glyphId)
    pos.add(
      (
        xAdv: b.pos[i].xAdvance,
        xOff: b.pos[i].xOffset,
        yAdv: b.pos[i].yAdvance,
        yOff: b.pos[i].yOffset,
      )
    )
  (gids, pos)

test "shape applies gsub substitution end to end":
  let fontBytes = fontWith(buildGsubSingleMap(1u16, 10u16), @[])
  let (gids, _) = shapeText(fontBytes, "AB", @[globalFeature(tagFromStr("smcp"), 1)])
  check gids == @[10u32, 2u32]

test "shape applies gpos kerning end to end":
  let fontBytes = fontWith(@[], buildGposKern(1u16, 2u16, -80i16))
  let (gids, pos) = shapeText(fontBytes, "AB", @[globalFeature(tagFromStr("kern"), 1)])
  check gids == @[1u32, 2u32]
  check pos[0].xAdv == 520i32
  check pos[1].xAdv == 600i32

test "shape applies gsub then gpos in order":
  let fontBytes =
    fontWith(buildGsubSingleMap(1u16, 10u16), buildGposKern(10u16, 2u16, -80i16))
  let (gids, pos) = shapeText(
    fontBytes,
    "AB",
    @[globalFeature(tagFromStr("smcp"), 1), globalFeature(tagFromStr("kern"), 1)],
  )
  check gids == @[10u32, 2u32]
  check pos[0].xAdv == 520i32
  check pos[1].xAdv == 600i32
  let stale =
    fontWith(buildGsubSingleMap(1u16, 10u16), buildGposKern(1u16, 2u16, -80i16))
  let (gids2, pos2) = shapeText(
    stale,
    "AB",
    @[globalFeature(tagFromStr("smcp"), 1), globalFeature(tagFromStr("kern"), 1)],
  )
  check gids2 == @[10u32, 2u32]
  check pos2[0].xAdv == 600i32
  check pos2[1].xAdv == 600i32

test "substitute spaces get their own widths and native spaces keep their metrics":
  let cmap = buildCmap12(
    @[
      (codepoint: 32'u32, glyph: 1'u32),
      (codepoint: 44'u32, glyph: 4'u32),
      (codepoint: 49'u32, glyph: 3'u32),
      (codepoint: 65'u32, glyph: 2'u32),
      (codepoint: 0x2009'u32, glyph: 5'u32),
    ]
  )
  let fontBytes = buildFontRaw(
    baseTables(cmap, [500'u16, 600'u16, 700'u16, 440'u16, 190'u16, 290'u16])
  )
  let text = "A\u2003\u2002\u2006\u200A\u2007\u2008\u202F\u205F\u2009A"
  let (gids, positions) = shapeText(fontBytes, text, @[])
  check gids == @[2'u32, 1, 1, 1, 1, 1, 1, 1, 1, 5, 2]
  let expected = [700'i32, 1000, 500, 167, 63, 440, 190, 300, 222, 290, 700]
  require positions.len == expected.len
  for i, advance in expected:
    check positions[i].xAdv == advance

  var font = newShaperFont(parseFont(fontBytes))
  font.setScaleSeparate(800, 1201)
  var vertical = newBuffer()
  vertical.direction = dirTopToBottom
  vertical.pushStr("A\u2003\u2006A")
  font.shape(vertical)
  require vertical.len == 4
  check vertical.pos[1].yAdvance == -1201
  check vertical.pos[2].yAdvance == -200

test "GDEF keeps missing marks at the notdef advance and zeroes actual mark glyphs":
  let cmap = buildCmap12(
    @[(codepoint: 0x0628'u32, glyph: 1'u32), (codepoint: 0x064e'u32, glyph: 2'u32)]
  )
  var tables = baseTables(cmap, [500'u16, 600'u16, 200'u16])
  tables.add((name: "GPOS", data: buildGposKern(1, 2, -80)))
  let missing = "\u0628\u0650"
  let real = "\u0628\u064e"

  let noGdef = buildFontRaw(tables)
  check shapeText(noGdef, missing, @[]).pos[0].xAdv == 0

  var gdef: seq[uint8] = @[]
  gdef.putU32(0x00010000u32)
  gdef.putU16(12) # GlyphClassDef offset.
  for _ in 0 ..< 3:
    gdef.putU16(0)
  gdef.putU16(1) # ClassDef format 1.
  gdef.putU16(0) # First glyph ID.
  gdef.putU16(3) # Three classes, starting with .notdef.
  for cls in [1'u16, 1'u16, 3'u16]:
    gdef.putU16(cls)
  tables.add((name: "GDEF", data: gdef))
  let withGdef = buildFontRaw(tables)

  let missingResult = shapeText(withGdef, missing, @[])
  require missingResult.gids == @[0'u32, 1'u32]
  check missingResult.pos[0].xAdv == 500
  let realResult = shapeText(withGdef, real, @[])
  require realResult.gids == @[2'u32, 1'u32]
  check realResult.pos[0].xAdv == 0

test "rejects truncated font bytes before creating a shaper":
  let bytes = fontWith(@[], @[])
  var truncated = newString(16)
  for i in 0 ..< truncated.len:
    truncated[i] = char(bytes[i])
  var rejected = false
  try:
    discard parseFontString(truncated)
  except FontErrorRef as error:
    check error.msg == "font too small for table directory"
    rejected = true
  check rejected

test "skips a malformed substitution table in a parsed font":
  let badGsub = @[0u8, 1, 0, 0, 0xff, 0xff, 0, 0, 0, 0]
  let (gids, pos) = shapeText(fontWith(badGsub, @[]), "AB", @[])
  check gids == @[1u32, 2u32]
  check pos[0].xAdv == 600
  check pos[1].xAdv == 600

test "serializes codepoints without truncating their upper digits":
  var buf = newBuffer()
  buf.push(0x41u32, 0)
  buf.push(0x10ffffu32, 1)
  buf.push(0x12345678u32, 5)
  check buf.serialize(NoGlyphNames) == "<U+0041=0|U+10FFFF=1|U+12345678=5>"

test "mixed Hebrew and Latin retain visual order and UTF-8 byte mapping":
  let visual = visualRuns("abc אב", bdLtr)
  check visual.text == "abc בא"
  check visual.runs.len == 2
  check visual.map == @[0, 1, 2, 3, 6, 7, 4, 5, 8]
