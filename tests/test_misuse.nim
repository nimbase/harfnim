## Out-of-range values passed through the public API must fail the
## buffer, not read out of bounds. Release builds run shaping without
## runtime checks, so these must pass in every build mode with no Defect.

import std/options
import unittest

import harfnim
import harfnim/ot/[apply, coverage, gpos, gsub]

proc glyphBuffer(gids: openArray[uint32]): Buffer =
  result = newBuffer()
  result.pushCodepoints(gids)
  result.contentType = some(contentGlyphs)
  for i in 0 ..< result.len:
    result.info[i].mask = 1u32

let coverOne = parseCoverage([0u8, 1, 0, 1, 0, 1], 0)

test "hand-built lookup naming a missing subtable is skipped":
  var buf = glyphBuffer([1u32, 2, 3])
  let lookup = Lookup(order: @[(lkSingle, 5), (lkLigature, -1)])
  check not buf.applyLookup(initGsubData(), lookup, 1u32)
  check buf.successful

test "hand-built pos lookup naming a missing subtable is skipped":
  var buf = glyphBuffer([1u32, 2, 3])
  let single = PosLookup(order: @[(pkPair, 3)])
  check not buf.applyPosLookup(initGposData(), single, 1u32, defaultScale())
  let many = PosLookup(order: @[(pkPair, 3), (pkPair, 7)])
  check not buf.applyPosLookup(initGposData(), many, 1u32, defaultScale())

test "a valid hand-built lookup still applies":
  var buf = glyphBuffer([1u32, 2])
  let lookup = Lookup(order: @[(lkSingle, 0)], singleSubsts: @[
    SingleSubst(coverage: coverOne, kind: ssDelta, delta: 9)])
  buf.clearOutput()
  check buf.applyLookup(initGsubData(), lookup, 1u32)
  discard buf.sync()
  check buf.info[0].glyphId == 10u32

test "counters past the storage fail the pass":
  let lookup = Lookup(order: @[(lkSingle, 0)], singleSubsts: @[
    SingleSubst(coverage: coverOne, kind: ssDelta, delta: 9)])
  for bad in 0 .. 4:
    var buf = glyphBuffer([1u32, 2, 3])
    case bad
    of 0: buf.len = buf.info.len + 1000
    of 1: buf.len = -1
    of 2: buf.idx = -7
    of 3: buf.outLen = -2
    else: buf.contextLen[0] = 99
    check not buf.applyLookup(initGsubData(), lookup, 1u32)
    check not buf.successful
    check not buf.applyPosLookup(initGposData(), PosLookup(), 1u32, defaultScale())

test "buffer procs reject out-of-range arguments":
  var buf = glyphBuffer([1u32, 2, 3])
  buf.mergeClusters(-5, 1000)
  buf.sort(-3, 2, proc(a, b: GlyphInfo): bool = a.glyphId > b.glyphId)
  buf.setGlyphFlagsRange(UnsafeToBreak, some(-4), some(2), some(false),
    none(bool))
  check buf.nextSyllable(-1) == -1
  buf.clearOutput()
  check not buf.shiftForward(-3)
  buf.idx = -1
  buf.replaceGlyphs(1, 1, [7u32])
  check not buf.successful

test "negative length is refused before any write":
  var buf = newBuffer()
  check not buf.setLength(-1)
  buf.len = -1
  buf.push(65u32, 0u32)
  check buf.len == -1
  check buf.glyphInfosView().len == 0
  check buf.glyphPositions().len == 0

test "public counters are clamped by readers":
  var buf = glyphBuffer([1u32, 2, 3])
  buf.contextLen = [99, -4]
  check buf.preContextCodepoints().len == ContextLength
  check buf.postContextCodepoints().len == 0
  buf.len = 1000
  buf.resetClusters()
  buf.setMasks(2u32, 2u32, 0u32, 10u32)
  buf.guessSegmentProperties()
  var g = GlyphInfo()
  g.setVarU8(7, 0, 5u8)
  check g.getVarU8(7, 0) == 5u8
