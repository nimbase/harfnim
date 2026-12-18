## One parsed font shared by several threads.
##
## Threads receive copies of a single ShaperFont before anything has been
## shaped or drawn with it, so they race to fill every lazy cache: loca,
## cmap, GSUB and GPOS headers and lookup bodies. Each copy moves
## between variation locations and scales on its own. Every result must
## match what a separate font produces on one thread.
##
## All fonts are synthetic; no binary fixtures.

import std/[atomics, monotimes, options, os, times, typedthreads]
import unittest

import pkg/thetos/atom

import harfnim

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

proc putFixed(s: var seq[uint8], v: float32) =
  s.putU32(cast[uint32](int32(v * 65536.0f32)))

proc putF2dot14(s: var seq[uint8], v: float64) =
  s.putI16(int16(v * 16384.0))

proc pad4(s: var seq[uint8]) =
  while s.len mod 4 != 0:
    s.add(0u8)

proc buildCmap(): seq[uint8] =
  # Format 4: A, B, C map to glyphs 1, 2, 3.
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

proc simpleGlyph(points: openArray[tuple[x, y: int16]]): seq[uint8] =
  # One closed contour of on-curve points with word coordinates.
  result.putU16(1u16)
  for v in [0i16, 0, 100, 100]:
    result.putI16(v)
  result.putU16(uint16(points.len - 1))
  result.putU16(0u16)
  for _ in points:
    result.add(1u8)
  var last = 0i16
  for p in points:
    result.putI16(p.x - last)
    last = p.x
  last = 0
  for p in points:
    result.putI16(p.y - last)
    last = p.y
  if result.len mod 2 != 0:
    result.add(0u8)

proc compositeOf(gid: uint16, dx, dy: int16): seq[uint8] =
  result.putI16(-1i16)
  for v in [0i16, 0, 100, 100]:
    result.putI16(v)
  result.putU16(0x0003u16) # word arguments, x/y values
  result.putU16(gid)
  result.putI16(dx)
  result.putI16(dy)

proc pointDeltas(count: int, xs, ys: openArray[int8]): seq[uint8] =
  # Glyph variation data with one private-peak tuple at wght max that
  # covers every point.
  var deltas: seq[uint8]
  deltas.add(uint8(count + 3))
  for i in 0 ..< count + 4:
    deltas.add(
      uint8(
        cast[int8](if i < xs.len:
          xs[i]
        else:
          0)
      )
    )
  deltas.add(uint8(count + 3))
  for i in 0 ..< count + 4:
    deltas.add(
      uint8(
        cast[int8](if i < ys.len:
          ys[i]
        else:
          0)
      )
    )
  var points = @[0u8] # all points
  result.putU16(1u16) # one tuple
  result.putU16(10u16) # data offset
  result.putU16(uint16(points.len + deltas.len))
  result.putU16(0xA000u16) # embedded peak, private points
  result.putF2dot14(1.0)
  result.add(points)
  result.add(deltas)
  if result.len mod 2 != 0:
    result.add(0u8)

proc buildGvar(glyphData: seq[seq[uint8]]): seq[uint8] =
  result.putU16(1u16)
  result.putU16(0u16)
  result.putU16(1u16) # axis count
  result.putU16(0u16) # shared tuples
  let sharedOff = 20 + (glyphData.len + 1) * 2
  result.putU32(uint32(sharedOff))
  result.putU16(uint16(glyphData.len))
  result.putU16(0u16) # short offsets
  result.putU32(uint32(sharedOff))
  var cur = 0
  for d in glyphData:
    result.putU16(uint16(cur div 2))
    cur += d.len
  result.putU16(uint16(cur div 2))
  for d in glyphData:
    result.add(d)

proc buildFvar(): seq[uint8] =
  result.putU32(0x00010000u32)
  result.putU16(16u16)
  result.putU16(2u16)
  result.putU16(1u16)
  result.putU16(20u16)
  result.putU16(0u16)
  result.putU16(6u16)
  result.putTag("wght")
  result.putFixed(100.0f32)
  result.putFixed(400.0f32)
  result.putFixed(900.0f32)
  result.putU16(0u16)
  result.putU16(256u16)

proc buildHvar(): seq[uint8] =
  # Glyph 1 grows by 50 units at wght max; the others stay put.
  var regions: seq[uint8]
  regions.putU16(1u16)
  regions.putU16(1u16)
  regions.putF2dot14(0.0)
  regions.putF2dot14(1.0)
  regions.putF2dot14(1.0)
  var data: seq[uint8]
  data.putU16(2u16) # rows
  data.putU16(1u16) # word deltas
  data.putU16(1u16) # region count
  data.putU16(0u16)
  data.putI16(0i16)
  data.putI16(50i16)
  var store: seq[uint8]
  store.putU16(1u16)
  store.putU32(12u32)
  store.putU16(1u16)
  store.putU32(uint32(12 + regions.len))
  store.add(regions)
  store.add(data)
  var map = @[0u8, 0u8] # format 0, one-byte entries, one inner bit
  map.putU16(4u16)
  map.add([0u8, 1u8, 0u8, 0u8])
  result.putU16(1u16)
  result.putU16(0u16)
  result.putU32(20u32)
  result.putU32(uint32(20 + store.len))
  result.putU32(0u32)
  result.putU32(0u32)
  result.add(store)
  result.add(map)

proc layoutHeader(feature: string, lookup: seq[uint8]): seq[uint8] =
  # One latn script whose default language enables one feature with one
  # lookup.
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
  result.putTag(feature)
  result.putU16(8u16)
  result.putU16(0u16)
  result.putU16(1u16)
  result.putU16(0u16)
  result.putU16(1u16)
  result.putU16(4u16)
  result.add(lookup)

proc buildGsub(): seq[uint8] =
  # liga: C (glyph 3) becomes B (glyph 2).
  var lookup: seq[uint8]
  lookup.putU16(1u16) # single substitution
  lookup.putU16(0u16)
  lookup.putU16(1u16)
  lookup.putU16(8u16)
  lookup.putU16(2u16) # format 2
  lookup.putU16(8u16)
  lookup.putU16(1u16)
  lookup.putU16(2u16)
  lookup.putU16(1u16) # coverage format 1
  lookup.putU16(1u16)
  lookup.putU16(3u16)
  layoutHeader("liga", lookup)

proc buildGpos(): seq[uint8] =
  # kern: A followed by B moves B 80 units closer.
  var lookup: seq[uint8]
  lookup.putU16(2u16) # pair positioning
  lookup.putU16(0u16)
  lookup.putU16(1u16)
  lookup.putU16(8u16)
  lookup.putU16(1u16) # format 1
  lookup.putU16(12u16) # coverage
  lookup.putU16(0x0004u16) # first value: x advance
  lookup.putU16(0u16)
  lookup.putU16(1u16)
  lookup.putU16(18u16) # pair set
  lookup.putU16(1u16) # coverage format 1
  lookup.putU16(1u16)
  lookup.putU16(1u16)
  lookup.putU16(1u16) # pair set: one pair
  lookup.putU16(2u16)
  lookup.putI16(-80i16)
  layoutHeader("kern", lookup)

proc buildFont(): seq[uint8] =
  let glyphs = @[
    newSeq[uint8](),
    simpleGlyph([(0i16, 0i16), (100i16, 0i16), (50i16, 100i16)]),
    simpleGlyph([(0i16, 0i16), (100i16, 0i16), (100i16, 100i16), (0i16, 100i16)]),
    compositeOf(1u16, 30i16, 0i16),
  ]
  var glyf: seq[uint8]
  var loca: seq[uint8]
  for g in glyphs:
    loca.putU16(uint16(glyf.len div 2))
    glyf.add(g)
  loca.putU16(uint16(glyf.len div 2))
  let gvar = buildGvar(
    @[
      newSeq[uint8](),
      pointDeltas(3, [0i8, 0, 0], [0i8, 0, 60]),
      pointDeltas(4, [0i8, 40, 40, 0], []),
      newSeq[uint8](),
    ]
  )
  var head: seq[uint8]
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
  head.putI16(0i16) # short loca
  head.putI16(0i16)
  head.putU16(0u16)
  var hhea: seq[uint8]
  hhea.putU32(0x00010000u32)
  hhea.putI16(800i16)
  hhea.putI16(-200i16)
  hhea.putI16(0i16)
  hhea.putU16(600u16)
  for _ in 0 ..< 11:
    hhea.putI16(0i16)
  hhea.putU16(uint16(glyphs.len))
  var maxp: seq[uint8]
  maxp.putU32(0x00005000u32)
  maxp.putU16(uint16(glyphs.len))
  var hmtx: seq[uint8]
  for advance in [500u16, 600, 550, 650]:
    hmtx.putU16(advance)
    hmtx.putI16(0i16)
  let tables = @[
    ("GPOS", buildGpos()),
    ("GSUB", buildGsub()),
    ("HVAR", buildHvar()),
    ("cmap", buildCmap()),
    ("fvar", buildFvar()),
    ("glyf", glyf),
    ("gvar", gvar),
    ("head", head),
    ("hhea", hhea),
    ("hmtx", hmtx),
    ("loca", loca),
    ("maxp", maxp),
  ]
  result.putU32(0x00010000u32)
  result.putU16(uint16(tables.len))
  result.putU16(128u16)
  result.putU16(3u16)
  result.putU16(64u16)
  var off = 12 + tables.len * 16
  for (name, data) in tables:
    result.putTag(name)
    result.putU32(0u32)
    result.putU32(uint32(off))
    result.putU32(uint32(data.len))
    off += (data.len + 3) and not 3
  for (_, data) in tables:
    result.add(data)
    result.pad4()

const
  weights = [400.0f32, 650.0f32, 900.0f32]
  scales = [1000i32, 2048i32]
  text = "ABCACBAB"
  glyphCount = 4
  threadCount = 8

type
  Snapshot = object
    glyphs: seq[uint32]
    positions: seq[tuple[xAdv, yAdv, xOff, yOff: int32]]
    outlines: array[glyphCount, seq[DrawOp]]
    drawn: array[glyphCount, bool]
    extents: array[glyphCount, Option[GlyphExtents]]
    advances: array[glyphCount, int32]

  Job = object
    font: ShaperFont
    expected: array[weights.len, array[scales.len, Snapshot]]
    rounds: int
    first: int

proc configure(font: var ShaperFont, weight: float32, scale: int32) =
  font.setVariations([(tagFromStr("wght").toU32(), weight)])
  font.setScale(scale)

proc snapshot(font: ShaperFont, liga = true): Snapshot =
  var buf = newBuffer()
  buf.pushStr(text)
  font.shape(
    buf, withDefaultFeatures([globalFeature(tagFromStr("liga"), uint32(liga))])
  )
  for i in 0 ..< buf.len:
    result.glyphs.add buf.info[i].glyphId
    let p = buf.pos[i]
    result.positions.add (p.xAdvance, p.yAdvance, p.xOffset, p.yOffset)
  for gid in 0 ..< glyphCount:
    var ops: seq[DrawOp]
    proc collect(op: DrawOp) =
      ops.add op

    result.drawn[gid] = font.drawGlyph(newGlyphId(uint32(gid)), collect)
    result.outlines[gid] = ops
    result.extents[gid] = font.glyphExtents(newGlyphId(uint32(gid)))
    result.advances[gid] = font.hAdvance(newGlyphId(uint32(gid)))

var ready, mismatches: Atomic[int]

proc worker(job: Job) {.thread.} =
  # The cast covers only the draw callback types, which carry no gcsafe
  # effect.
  {.cast(gcsafe).}:
    defer:
      clearThreadHintCaches()
    var font = job.font
    # Start with a cold font on every thread, including the last to start.
    let deadline = getMonoTime() + initDuration(seconds = 60)
    ready.atomicInc()
    while ready.load() < threadCount and getMonoTime() < deadline:
      # Yield without a millisecond delay that could hide a first-use race.
      sleep(0)
    doAssert ready.load() == threadCount
    for round in 0 ..< job.rounds:
      let k = job.first + round
      let w = k mod weights.len
      let s = (k div weights.len) mod scales.len
      # Exercise per-thread outline eviction and concurrent replacement
      # of the shared feature schedule.
      font.configure(weights[w], scales[s])
      if font.snapshot(liga = w != 1) != job.expected[w][s]:
        mismatches.atomicInc()

test "copies of one font shape and draw the same on every thread":
  let bytes = buildFont()
  var expected: array[weights.len, array[scales.len, Snapshot]]
  block:
    var reference = newShaperFont(parseFont(bytes))
    for w, weight in weights:
      for s, scale in scales:
        reference.configure(weight, scale)
        expected[w][s] = reference.snapshot(liga = w != 1)
  # The test font must exercise every shared path.
  let base = expected[0][0]
  check base.glyphs == @[1u32, 2, 2, 1, 2, 2, 1, 2]
  check expected[1][0].glyphs[2] == 3 # liga disabled
  check base.positions[0].xAdv == 520i32 # kerned A
  check base.drawn[3] # composite outline through loca
  check expected[2][0].advances[1] == 650i32 # HVAR at wght max
  check expected[2][0].outlines[1] != base.outlines[1] # gvar
  check expected[0][1].positions != base.positions # scale

  let shared = newShaperFont(parseFont(bytes))
  var threads: array[threadCount, Thread[Job]]
  for i in 0 ..< threadCount:
    createThread(
      threads[i], worker, Job(font: shared, expected: expected, rounds: 120, first: i)
    )
  joinThreads(threads)
  check mismatches.load() == 0
  # Threads changed only their own copies.
  check shared.normalizedCoords() == @[0.0f32]
  check shared.snapshot() == expected[0][0]
  check shared.hasCachedOutline(newGlyphId(1))
  clearThreadHintCaches()
  check not shared.hasCachedOutline(newGlyphId(1))

test "copies share the font bytes and variation coordinates":
  static:
    doAssert not compiles(block:
      var shaper: ShaperFont
      shaper.font = default(SfntFont)
    )
  var font = newShaperFont(parseFont(buildFont()))
  font.setNormalizedCoords([0.75f32])
  let copy = font
  check copy.font == font.font
  check copy.font.bytes[0].unsafeAddr == font.font.bytes[0].unsafeAddr
  check copy.ttTag == font.ttTag
  check copy.varCoords[0].unsafeAddr == font.varCoords[0].unsafeAddr

test "a font can be published through a thetos Atom":
  # Atom rejects Nim refs at compile time under --mm:arc and --mm:orc, so
  # this compiles only while fonts hold no refs.
  var cell: Atom[ShaperFont]
  cell.store(newShaperFont(parseFont(buildFont())))
  let font = cell.load()
  check font.nominalGlyph(0x41u32) == some(newGlyphId(1u32))
