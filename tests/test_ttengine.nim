## A3 engine tests: decode/dispatch plus every opcode category.
## Bytecode-driven wherever possible; expectations mirror skrifa's
## engine unit tests (stack/control-flow/definition/graphics/logical/
## arith/round/delta/outline vectors).

import std/unittest

import harfnim
import harfnim/tt/zone

proc axisZone(): TtZone =
  ## Four x-axis points (p0..p3) in one contour; unscaled == scaled
  ## (scale 1.0) so MD-unscaled and IUP math stay trivial.
  result = TtZone(contours: @[3])
  for (x, y) in [(0i32, 0i32), (132i32, 0i32), (100i32, 0i32),
      (192i32, 0i32)]:
    result.pts.add(zone.TtPoint(ux: x, uy: y, x: x, y: y, ox: x,
      oy: y, onCurve: true))

proc freshEngine(): TtEngine =
  result.gfx = defaultGraphics(65536, 16, smoothTarget(smNormal))
  result.stack = newValueStack(64, false)
  result.funcs = newDefMap(8, true)
  result.instrs = newDefMap(8, true)
  result.cvt = newCvt(32)
  result.stor = newStorage(32)
  result.prog = newProgramState(@[], @[], @[], tpGlyph)
  result.zones[0] = TtZone(pts: newSeq[zone.TtPoint](8))
  result.zones[1] = axisZone()

proc run(e: var TtEngine, code: seq[uint8], pedantic = false) =
  ## Installs `code` as the glyph program, resets, forces classic
  ## (non-backward-compatible) point motion like skrifa's MockEngine
  ## tests, and executes. The stack is cleared so each snippet starts
  ## fresh (the engine itself preserves it across programs, like
  ## skrifa, for fpgm->prep->glyph communication).
  e.prog = newProgramState(@[], @[], code, tpGlyph)
  e.reset(tpGlyph, pedantic)
  e.stack.clear()
  e.gfx.backwardCompat = false
  e.run()

proc step(e: var TtEngine, code: seq[uint8]) =
  ## Executes `code` as a follow-up glyph snippet without resetting
  ## graphics, stack, or zones (for SRP2-then-SHP style scenarios).
  e.prog.code[2] = code
  e.prog.current = tpGlyph
  e.prog.cursor = TtCursor(code: e.prog.code[2], pc: 0)
  e.run()

proc runFont(e: var TtEngine, code: seq[uint8], pedantic = false) =
  ## Installs `code` as the font program and executes it (for FDEF/
  ## IDEF tests, which are illegal in glyph programs).
  e.prog = newProgramState(code, @[], @[], tpFont)
  e.stack.clear()
  e.runProgram(tpFont, pedantic)

proc expectKind(e: var TtEngine, code: seq[uint8],
    k: TtErrorKind, pedantic = false) =
  var got = false
  try:
    e.run(code, pedantic)
  except TtError as err:
    got = true
    check err.kind == k
  check got

proc stackVals(e: TtEngine): seq[int32] =
  result = @[]
  for i in 0 ..< e.stack.len:
    result.add(e.stack.buf[i])

test "push and add":
  var e = freshEngine()
  e.run(@[byte 0xB0, 10, 0xB0, 20, 0x60])
  check e.stackVals == @[30i32]

test "stack dup/swap/depth/pop/clear":
  var e = freshEngine()
  e.run(@[byte 0xB0, 1, 0xB0, 2, 0x23])
  check e.stackVals == @[2i32, 1i32]
  e.run(@[byte 0xB0, 1, 0xB0, 2, 0x24])
  check e.stackVals == @[1i32, 2i32, 2i32]
  e.run(@[byte 0xB0, 1, 0xB0, 2, 0x21])
  check e.stackVals == @[1i32]
  e.run(@[byte 0xB0, 1, 0xB0, 2, 0x22])
  check e.stackVals.len == 0

test "stack cindex/mindex/roll":
  var e = freshEngine()
  e.run(@[byte 0xB0, 1, 0xB0, 2, 0xB0, 3, 0xB0, 1, 0x25])
  check e.stackVals == @[1i32, 2i32, 3i32, 3i32]
  e.run(@[byte 0xB0, 4, 0xB0, 10, 0xB0, 2, 0xB0, 1, 0xB0, 3,
    0xB0, 1, 0x26])
  check e.stackVals == @[4i32, 10i32, 2i32, 1i32, 3i32]
  e.run(@[byte 0xB0, 1, 0xB0, 2, 0xB0, 3, 0x8A])
  check e.stackVals == @[2i32, 3i32, 1i32]

test "pushw and npush forms":
  var e = freshEngine()
  e.run(@[byte 0xB8, 0xFF, 0x38])
  check e.stackVals == @[-200i32]
  e.run(@[byte 0x41, 2, 0x12, 0x34, 0xFF, 0x9C])
  check e.stackVals == @[0x1234i32, -100i32]
  e.run(@[byte 0x40, 3, 7, 8, 9])
  check e.stackVals == @[7i32, 8i32, 9i32]

test "if else branches":
  var e = freshEngine()
  e.run(@[byte 0xB0, 1, 0x58, 0xB0, 10, 0x1B, 0xB0, 20, 0x59])
  check e.stackVals == @[10i32]
  e.run(@[byte 0xB0, 0, 0x58, 0xB0, 10, 0x1B, 0xB0, 20, 0x59])
  check e.stackVals == @[20i32]

test "jumps forward":
  var e = freshEngine()
  e.run(@[byte 0xB0, 3, 0x1C, 0xB0, 99, 0xB0, 7])
  check e.stackVals == @[7i32]
  e.run(@[byte 0xB0, 3, 0xB0, 1, 0x78, 0xB0, 99, 0xB0, 7])
  check e.stackVals == @[7i32]
  e.run(@[byte 0xB0, 3, 0xB0, 0, 0x78, 0xB0, 99, 0xB0, 7])
  check e.stackVals == @[99i32, 7i32]
  e.run(@[byte 0xB0, 3, 0xB0, 1, 0x79, 0xB0, 99, 0xB0, 7])
  check e.stackVals == @[99i32, 7i32]
  e.run(@[byte 0xB0, 3, 0xB0, 0, 0x79, 0xB0, 99, 0xB0, 7])
  check e.stackVals == @[7i32]

test "invalid jump offset -1":
  var e = freshEngine()
  e.expectKind(@[byte 0xB0, 0, 0x1C], teInvalidJump)

test "backward jumps exhaust the work budget":
  var e = freshEngine()
  # PUSHW -3; JMPR  ->  jumps back to pc 0 until the budget trips.
  e.expectKind(@[byte 0xB8, 0xFF, 0xFD, 0x1C],
    teExceededExecutionBudget)

test "define and call functions":
  var e = freshEngine()
  let fontCode = @[byte 0xB1, 1, 0, 0x2C, 0xB0, 2, 0x60, 0x2D,
    0x2C, 0xB0, 0, 0x2B, 0xB1, 5, 0, 0x2A, 0x65, 0x2D]
  e.prog.code[0] = fontCode
  e.prog.code[2] = @[byte 0xB0, 10, 0xB0, 1, 0x2B]
  e.runProgram(tpFont, false)
  e.runProgram(tpGlyph, false)
  e.gfx.backwardCompat = false
  check e.stackVals == @[-22i32]

test "later definitions override earlier ones":
  var e = freshEngine()
  e.prog.code[0] = @[byte 0xB0, 0, 0x2C, 0xB0, 2, 0x60, 0x2D,
    0xB0, 0, 0x2C, 0xB0, 2, 0x61, 0x2D]
  e.prog.code[2] = @[byte 0xB0, 10, 0xB0, 0, 0x2B]
  e.runProgram(tpFont, false)
  e.runProgram(tpGlyph, false)
  check e.stackVals == @[8i32]

test "calls reach across programs":
  var e = freshEngine()
  e.prog.code[0] = @[byte 0xB0, 0, 0x2C, 0xB0, 2, 0x60, 0x2D]
  e.prog.code[1] = @[byte 0xB0, 40, 0xB0, 0, 0x2B, 0x65]
  e.runProgram(tpFont, false)
  e.runProgram(tpControl, false)
  check e.stackVals == @[-42i32]

test "loopcall budget":
  var e = freshEngine()
  # FDEF 0 (empty); FDEF 1 loop-calls it 101 times (limit is 100).
  e.prog.code[0] = @[byte 0xB1, 1, 0, 0x2C, 0x2D, 0x2C,
    0xB1, 101, 0, 0x2A, 0xB0, 1, 0x2A, 0x2D]
  e.prog.code[2] = @[byte 0xB0, 10, 0xB0, 1, 0x2B]
  e.runProgram(tpFont, false)
  var got = false
  try:
    e.runProgram(tpGlyph, false)
  except TtError as err:
    got = true
    check err.kind == teExceededExecutionBudget
  check got

test "idef defines a future opcode":
  var e = freshEngine()
  e.prog.code[0] = @[byte 0xB0, 0x93, 0x89, 0xB0, 2, 0x60, 0x2D,
    0xB0, 0, 0x2C, 0x93, 0x65, 0x2D]
  e.prog.code[2] = @[byte 0xB0, 10, 0xB0, 0, 0x2B]
  e.runProgram(tpFont, false)
  e.runProgram(tpGlyph, false)
  check e.stackVals == @[-12i32]

proc expectFontKind(e: var TtEngine, code: seq[uint8],
    k: TtErrorKind, pedantic = false) =
  var got = false
  try:
    e.runFont(code, pedantic)
  except TtError as err:
    got = true
    check err.kind == k
  check got

test "definition faults":
  var e = freshEngine()
  e.expectFontKind(@[byte 0xB0, 1, 0x2C, 0x2C, 0x2D, 0x2D],
    teNestedDefinition)
  e.expectKind(@[byte 0xB0, 0, 0x2C, 0x2D], teDefinitionInGlyphProgram)
  e.expectKind(@[byte 0xB0, 111, 0x2B], teInvalidDefinition)
  e.expectKind(@[byte 0x2D], teCallStackUnderflow)

test "unhandled opcode carries decode context":
  var e = freshEngine()
  var got = false
  try:
    e.run(@[byte 0x28])
  except TtError as err:
    got = true
    check err.kind == teUnhandledOpcode
    check err.pc == 0
    check err.opcode == 0x28
    check err.program == 2
  check got

test "too many definitions":
  var e = freshEngine()
  e.funcs = newDefMap(1, true)
  e.expectFontKind(@[byte 0xB0, 0, 0x2C, 0x2D, 0xB0, 1, 0x2C, 0x2D],
    teTooManyDefinitions)

test "oversize definition faults only when pedantic":
  var e = freshEngine()
  var code = @[byte 0xB0, 0, 0x2C]
  for _ in 0 .. 0xFFFF:
    code.add(0x65)
  code.add(0x2D)
  e.expectFontKind(code, teDefinitionTooLarge, true)
  var e2 = freshEngine()
  e2.runFont(code)
  check e2.stack.len == 0

test "infinite recursion overflows the call stack":
  var e = freshEngine()
  e.prog.code[0] = @[byte 0xB0, 0, 0x2C, 0xB0, 0, 0x2B, 0x2D]
  e.prog.code[2] = @[byte 0xB0, 0, 0x2B]
  e.runProgram(tpFont, false)
  var got = false
  try:
    e.runProgram(tpGlyph, false)
  except TtError as err:
    got = true
    check err.kind == teCallStackOverflow
  check got

test "cvt and storage read/write":
  var e = freshEngine()
  for i in 0 ..< 8:
    e.run(@[byte 0xB0, uint8(i), 0xB0, uint8(i * 2), 0x44])
  for i in 0 ..< 8:
    e.run(@[byte 0xB0, uint8(i), 0x45])
    check e.stack.pop() == int32(i * 2)
  var s = freshEngine()
  for i in 0 ..< 8:
    s.run(@[byte 0xB0, uint8(i), 0xB0, uint8(i * 2), 0x42])
  for i in 0 ..< 8:
    s.run(@[byte 0xB0, uint8(i), 0x43])
    check s.stack.pop() == int32(i * 2)

test "cvt/storage pedantry":
  var e = freshEngine()
  e.run(@[byte 0xB8, 0x03, 0xE8, 0xB0, 0, 0x44])
  check e.stack.len == 0
  e.run(@[byte 0xB8, 0x03, 0xE8, 0x45])
  check e.stack.pop() == 0
  e.expectKind(@[byte 0xB8, 0x03, 0xE8, 0xB0, 0, 0x44],
    teInvalidCvtIndex, true)
  e.expectKind(@[byte 0xB8, 0x03, 0xE8, 0x45],
    teInvalidCvtIndex, true)
  e.expectKind(@[byte 0xB8, 0x03, 0xE8, 0xB0, 0, 0x42],
    teInvalidStorageIndex, true)
  e.expectKind(@[byte 0xB8, 0x03, 0xE8, 0x43],
    teInvalidStorageIndex, true)

test "wcvtf scales font units":
  var e = freshEngine()
  e.run(@[byte 0xB0, 3, 0xB0, 100, 0x70])
  e.run(@[byte 0xB0, 3, 0x45])
  check e.stack.pop() == 100

test "vectors to axis and back":
  var e = freshEngine()
  e.run(@[byte 0x00])
  check e.gfx.proj == (0i32, 0x4000i32)
  check e.gfx.freedom == (0i32, 0x4000i32)
  check e.gfx.projAxis == axY
  e.run(@[byte 0x01])
  check e.gfx.proj == (0x4000i32, 0i32)
  check e.gfx.projAxis == axX
  e.run(@[byte 0xB8, 0x40, 0x00, 0xB8, 0x00, 0x00, 0x0A])
  check e.gfx.proj == (0x4000i32, 0i32)
  e.run(@[byte 0x0C])
  check e.stackVals == @[0x4000i32, 0i32]

test "reference and zone pointers":
  var e = freshEngine()
  e.run(@[byte 0xB0, 5, 0x10, 0xB0, 6, 0x11, 0xB0, 7, 0x12])
  check (e.gfx.rp0, e.gfx.rp1, e.gfx.rp2) == (5, 6, 7)
  e.run(@[byte 0xB0, 1, 0x16])
  check (e.gfx.zp0, e.gfx.zp1, e.gfx.zp2) == (1, 1, 1)
  e.expectKind(@[byte 0xB0, 2, 0x14], teInvalidZoneIndex)

test "round mode state":
  var e = freshEngine()
  for (op, mode) in [(0x18, rmGrid), (0x19, rmHalfGrid),
      (0x3D, rmDoubleGrid), (0x7D, rmDownToGrid), (0x7C, rmUpToGrid),
      (0x7A, rmOff)]:
    e.run(@[byte uint8(op)])
    check e.gfx.roundState.mode == mode
  e.run(@[byte 0xB0, 0, 0x76])
  check e.gfx.roundState.mode == rmSuper
  check e.gfx.roundState.period == 32
  e.run(@[byte 0xB0, 0, 0x77])
  check e.gfx.roundState.mode == rmSuper45

test "round opcode follows the mode":
  var e = freshEngine()
  e.run(@[byte 0x18, 0xB0, 32, 0x68])
  check e.stack.pop() == 64
  e.run(@[byte 0x7A, 0xB0, 32, 0x68])
  check e.stack.pop() == 32

test "loop counter and minimum distance":
  var e = freshEngine()
  e.run(@[byte 0xB0, 10, 0x17])
  check e.gfx.loopCounter == 10
  e.expectKind(@[byte 0xB8, 0xFF, 0xF6, 0x17], teNegativeLoopCounter)
  e.run(@[byte 0xB0, 64, 0x1A])
  check e.gfx.retained.minDistance == 64

test "scan and control state":
  var e = freshEngine()
  e.run(@[byte 0xB0, 50, 0x8D])
  check e.gfx.retained.scanType == 50
  e.run(@[byte 0xB0, 128, 0x1D])
  check e.gfx.retained.cutin == 128
  e.run(@[byte 0xB0, 100, 0x1E])
  check e.gfx.retained.singleWidthCutin == 100
  e.run(@[byte 0xB0, 100, 0x1F])
  check e.gfx.retained.singleWidth == 100
  e.run(@[byte 0x4E])
  check not e.gfx.retained.autoFlip
  e.run(@[byte 0x4D])
  check e.gfx.retained.autoFlip
  e.run(@[byte 0xB0, 172, 0x5E])
  check e.gfx.retained.deltaBase == 172
  e.run(@[byte 0xB0, 4, 0x5F])
  check e.gfx.retained.deltaShift == 4
  e.expectKind(@[byte 0xB0, 7, 0x5F], teInvalidStackValue)
  e.run(@[byte 0xB0, 0, 0x85])
  check not e.gfx.retained.scanControl
  e.run(@[byte 0xB8, 0x01, 0xFF, 0x85])
  check e.gfx.retained.scanControl

test "instctrl in prep and glyph programs":
  var e = freshEngine()
  e.prog.code[1] = @[byte 0xB0, 1, 0xB0, 1, 0x8E]
  e.runProgram(tpControl, false)
  check (e.gfx.retained.instructControl and 1) != 0
  e.prog.code[1] = @[byte 0xB0, 0, 0xB0, 1, 0x8E]
  e.runProgram(tpControl, false)
  check (e.gfx.retained.instructControl and 1) == 0
  e.prog.code[2] = @[byte 0xB0, 4, 0xB0, 3, 0x8E]
  e.runProgram(tpGlyph, false)
  check not e.gfx.backwardCompat
  e.prog.code[2] = @[byte 0xB0, 0, 0xB0, 3, 0x8E]
  e.runProgram(tpGlyph, false)
  check e.gfx.backwardCompat

test "logical comparisons":
  var e = freshEngine()
  e.run(@[byte 0xB0, 3, 0xB0, 5, 0x50])
  check e.stack.pop() == 1
  e.run(@[byte 0xB0, 5, 0xB0, 3, 0x50])
  check e.stack.pop() == 0
  e.run(@[byte 0xB0, 32, 0x56])
  check e.stack.pop() == 1
  e.run(@[byte 0xB0, 32, 0x57])
  check e.stack.pop() == 0
  e.run(@[byte 0xB0, 0, 0x5C])
  check e.stack.pop() == 1
  e.run(@[byte 0xB0, 1, 0xB0, 0, 0x5A])
  check e.stack.pop() == 0
  e.run(@[byte 0xB0, 1, 0xB0, 0, 0x5B])
  check e.stack.pop() == 1

test "arithmetic":
  var e = freshEngine()
  e.run(@[byte 0xB0, 7, 0xB0, 9, 0x60])
  check e.stack.pop() == 16
  e.run(@[byte 0xB8, 0x02, 0x80, 0xB8, 0x00, 0x80, 0x63])
  check e.stack.pop() == 1280
  e.run(@[byte 0xB8, 0x02, 0x80, 0xB8, 0x00, 0x80, 0x62])
  check e.stack.pop() == 320
  e.expectKind(@[byte 0xB0, 5, 0xB0, 0, 0x62], teDivideByZero)
  e.run(@[byte 0xB0, 100, 0x66])
  check e.stack.pop() == 64
  e.run(@[byte 0xB0, 100, 0x67])
  check e.stack.pop() == 128
  e.run(@[byte 0xB8, 0xFF, 0xF6, 0x64])
  check e.stack.pop() == 10

test "deltap moves a point at the matching ppem":
  var e = freshEngine()
  e.run(@[byte 0xB0, 0x77, 0xB0, 0, 0xB0, 1, 0x5D])
  check e.zones[1].pts[0].x == -8
  check e.zones[1].pts[0].touchX
  check not e.zones[1].pts[0].touchY

test "deltac adjusts the cvt at the matching ppem":
  var e = freshEngine()
  e.run(@[byte 0xB0, 0x77, 0xB0, 3, 0xB0, 1, 0x73])
  check e.cvt.vals[3] == -8

test "delta negative count is clamped, not hung":
  var e = freshEngine()
  e.run(@[byte 0xB0, 0, 0xB0, 0, 0xB8, 0xFF, 0xFF, 0x72])
  check e.stack.len == 2
  e.expectKind(@[byte 0xB0, 0, 0xB0, 0, 0xB8, 0xFF, 0xFF, 0x72],
    teInvalidStackValue, true)

test "getinfo reports version and smooth bits":
  var e = freshEngine()
  e.run(@[byte 0xB0, 1, 0x88])
  check e.stack.pop() == 40
  e.run(@[byte 0xB0, 8, 0x88])
  check e.stack.pop() == 0
  e.run(@[byte 0xB0, 64, 0x88])
  check e.stack.pop() == (1i32 shl 13)
  let smoothFlags = (1i32 shl 13) or (1i32 shl 17) or (1i32 shl 18) or (1i32 shl 19)
  for mode in [smNormal, smLight]:
    e.gfx.retained.target = smoothTarget(mode)
    e.run(@[byte 0xB8, 0x1D, 0x40, 0x88])
    check e.stack.pop() == smoothFlags
    e.run(@[byte 0xB0, 1, 0x88])
    check e.stack.pop() == 40
    e.run(@[byte 0xB0, 32, 0x88])
    check e.stack.pop() == 0
  # Full answers like FreeType's v35 grayscale interpreter: version 35,
  # the grayscale bit, and no ClearType bits.
  e.gfx.retained.target = smoothTarget(smFull)
  e.run(@[byte 0xB8, 0x1D, 0x40, 0x88])
  check e.stack.pop() == 0
  e.run(@[byte 0xB0, 1, 0x88])
  check e.stack.pop() == 35
  e.run(@[byte 0xB0, 32, 0x88])
  check e.stack.pop() == (1i32 shl 12)
  e.gfx.retained.target = smoothTarget(smFull, preserve = true)
  e.run(@[byte 0xB0, 1, 0x88])
  check e.stack.pop() == 40
  var m = freshEngine()
  m.gfx.retained.target = monoTarget()
  m.run(@[byte 0xB0, 64, 0x88])
  check m.stack.pop() == 0

test "getvariation and getdata need axes":
  var e = freshEngine()
  e.expectKind(@[byte 0x91], teUnhandledOpcode)
  e.expectKind(@[byte 0x92], teUnhandledOpcode)
  e.axisCount = 2
  e.coords = @[0x4000i32, -0x2000i32]
  e.run(@[byte 0x91])
  check e.stack.pop() == -0x2000i32
  check e.stack.pop() == 0x4000i32
  e.run(@[byte 0x92])
  check e.stack.pop() == 17

test "mdap rounds and touches":
  var e = freshEngine()
  e.run(@[byte 0xB0, 1, 0x2F])
  check e.zones[1].pts[1].x == 128
  check e.zones[1].pts[1].y == 0
  check e.zones[1].pts[1].touchX
  check (e.gfx.rp0, e.gfx.rp1) == (1, 1)
  var f = freshEngine()
  f.run(@[byte 0xB0, 2, 0x2E])
  check f.zones[1].pts[2].x == 100
  check f.zones[1].pts[2].touchX

test "miap honors the cutin":
  var e = freshEngine()
  e.cvt.vals[1] = 48
  e.run(@[byte 0xB0, 2, 0xB0, 1, 0x3F])
  # |48 - 100| < cutin so the CVT value wins, rounded 48 -> 64.
  check e.zones[1].pts[2].x == 64
  check (e.gfx.rp0, e.gfx.rp1) == (2, 2)
  var g = freshEngine()
  g.cvt.vals[1] = 100
  g.run(@[byte 0xB0, 2, 0xB0, 1, 0x3F])
  check g.zones[1].pts[2].x == 128

test "msirp sets distance from rp0":
  var e = freshEngine()
  e.gfx.rp0 = 0
  e.run(@[byte 0xB0, 1, 0xB8, 0xFF, 0xD6, 0x3A])
  check e.zones[1].pts[1].x == -42
  check e.zones[1].pts[1].y == 0
  check (e.gfx.rp1, e.gfx.rp2, e.gfx.rp0) == (0, 1, 0)
  e.step(@[byte 0xB0, 2, 0xB0, 0, 0x3B])
  check e.gfx.rp0 == 2

test "mdrp restores original distance":
  var e = freshEngine()
  e.gfx.rp0 = 0
  e.zones[1].pts[1].x = 200
  e.run(@[byte 0xB0, 1, 0xC0])
  check e.zones[1].pts[1].x == 132
  check (e.gfx.rp1, e.gfx.rp2) == (0, 1)
  var r = freshEngine()
  r.gfx.rp0 = 0
  r.run(@[byte 0xB0, 1, 0xD0])
  check r.gfx.rp0 == 1

test "mdrp minimum distance clamps":
  var e = freshEngine()
  e.gfx.rp0 = 0
  e.zones[1].pts[1].ux = 10
  e.zones[1].pts[1].ox = 10
  e.zones[1].pts[1].x = 10
  e.run(@[byte 0xB0, 1, 0xC8])
  check e.zones[1].pts[1].x == 64

test "mirp takes the cvt distance":
  var e = freshEngine()
  e.gfx.rp0 = 0
  e.cvt.vals[1] = 48
  e.run(@[byte 0xB0, 1, 0xB0, 1, 0xE0])
  check e.zones[1].pts[1].x == 48
  check (e.gfx.rp1, e.gfx.rp2) == (0, 1)

test "mirp rounds through the cutin":
  var e = freshEngine()
  e.gfx.rp0 = 0
  e.cvt.vals[1] = 48
  e.run(@[byte 0xB0, 1, 0xB0, 1, 0xE4])
  check e.zones[1].pts[1].x == 128

test "alignrp zeroes the distance":
  var e = freshEngine()
  e.gfx.rp0 = 0
  e.run(@[byte 0xB0, 1, 0x3C])
  check e.zones[1].pts[1].x == 0

test "shpix shifts along the freedom vector":
  var e = freshEngine()
  e.run(@[byte 0xB0, 1, 0xB0, 42, 0x38])
  check e.zones[1].pts[1].x == 174

test "shp shifts by the reference delta":
  var e = freshEngine()
  e.run(@[byte 0xB0, 1, 0x12])
  e.zones[1].pts[1].x = 200
  e.step(@[byte 0xB0, 2, 0x32])
  check e.zones[1].pts[2].x == 168

test "shc shifts a contour but skips the reference":
  var e = freshEngine()
  e.run(@[byte 0xB0, 1, 0x12])
  e.zones[1].pts[1].x = 200
  e.step(@[byte 0xB0, 0, 0x34])
  check e.zones[1].pts[0].x == 68
  check e.zones[1].pts[1].x == 200
  check e.zones[1].pts[2].x == 168
  check e.zones[1].pts[3].x == 260

test "shz shifts the zone":
  var e = freshEngine()
  e.run(@[byte 0xB0, 1, 0x12])
  e.zones[1].pts[1].x = 200
  e.step(@[byte 0xB0, 1, 0x36])
  check e.zones[1].pts[0].x == 68
  check e.zones[1].pts[2].x == 168

test "ip stretches with the reference range":
  var e = freshEngine()
  e.run(@[byte 0xB0, 0, 0x11, 0xB0, 3, 0x12])
  e.zones[1].pts[3].x = 260
  e.step(@[byte 0xB0, 1, 0x39])
  check e.zones[1].pts[1].x == 179

test "iup interpolates untouched points":
  var e = freshEngine()
  e.run(@[byte 0xB0, 2, 0x2E])
  e.run(@[byte 0xB0, 2, 0xB0, 64, 0x38])
  e.run(@[byte 0x31])
  check e.zones[1].pts[1].x == 196
  check e.zones[1].pts[2].x == 164
  check e.zones[1].pts[3].x == 256

test "utp clears the touch flag":
  var e = freshEngine()
  e.run(@[byte 0xB0, 1, 0x2E])
  check e.zones[1].pts[1].touchX
  e.run(@[byte 0xB0, 1, 0x29])
  check not e.zones[1].pts[1].touchX

test "flippt toggles on-curve":
  var e = freshEngine()
  e.run(@[byte 0xB0, 2, 0x17, 0xB0, 0, 0xB0, 1, 0x80])
  check not e.zones[1].pts[0].onCurve
  check not e.zones[1].pts[1].onCurve
  check e.zones[1].pts[2].onCurve

test "fliprange sets spans":
  var e = freshEngine()
  e.run(@[byte 0xB0, 0, 0xB0, 3, 0x82])
  check not e.zones[1].pts[0].onCurve
  check not e.zones[1].pts[3].onCurve
  e.run(@[byte 0xB0, 1, 0xB0, 2, 0x81])
  check not e.zones[1].pts[0].onCurve
  check e.zones[1].pts[1].onCurve
  check e.zones[1].pts[2].onCurve
  check not e.zones[1].pts[3].onCurve

test "gc measures along the projection vector":
  var e = freshEngine()
  e.run(@[byte 0xB0, 1, 0x46])
  check e.stack.pop() == 132
  e.run(@[byte 0xB0, 1, 0x47])
  check e.stack.pop() == 132

test "scfs sets the projected coordinate":
  var e = freshEngine()
  e.run(@[byte 0xB0, 1, 0xB8, 0x00, 0xC8, 0x48])
  check e.zones[1].pts[1].x == 200

test "md measures fitted and unfitted distances":
  var e = freshEngine()
  e.run(@[byte 0xB0, 3, 0xB0, 1, 0x4A])
  check e.stack.pop() == 60
  e.run(@[byte 0xB0, 3, 0xB0, 1, 0x49])
  check e.stack.pop() == 60

test "mppem and mps":
  var e = freshEngine()
  e.run(@[byte 0x4B])
  check e.stack.pop() == 16
  e.run(@[byte 0x4C])
  check e.stack.pop() == 1024

test "alignpts meets in the middle":
  var e = freshEngine()
  e.run(@[byte 0xB0, 0, 0xB0, 3, 0x27])
  check e.zones[1].pts[0].x == 96
  check e.zones[1].pts[3].x == 96

test "isect moves to the line crossing":
  var e = freshEngine()
  e.zones[1] = TtZone(contours: @[4])
  e.zones[1].pts = @[
    zone.TtPoint(ux: 0, uy: 0, x: 0, y: 0, ox: 0, oy: 0,
      onCurve: true),
    zone.TtPoint(ux: 64, uy: 0, x: 64, y: 0, ox: 64, oy: 0,
      onCurve: true),
    zone.TtPoint(ux: 32, uy: -64, x: 32, y: -64, ox: 32, oy: -64,
      onCurve: true),
    zone.TtPoint(ux: 32, uy: 64, x: 32, y: 64, ox: 32, oy: 64,
      onCurve: true),
    zone.TtPoint(ux: 0, uy: 64, x: 0, y: 64, ox: 0, oy: 64,
      onCurve: true),
  ]
  e.run(@[byte 0xB0, 4, 0xB0, 0, 0xB0, 1, 0xB0, 2, 0xB0, 3,
    0x0F])
  check e.zones[1].pts[4].x == 32
  check e.zones[1].pts[4].y == 0

test "near-orthogonal freedom vector neither moves nor touches":
  # FreeType 2.15 Compute_Funcs: |F_dot_P| < 0x1555 zeroes the move
  # vector, so ALIGNRP leaves the point alone and untouched. The old
  # skrifa rule (only |F_dot_P| < 0x400 was special) moved it ~4x
  # along y here.
  var e = freshEngine()
  e.gfx.rp0 = 0
  # SFVFS (0x1000, 0x3E00): normalizes to fv.x ~ 0x0FFE against the
  # x-axis projection, inside (0x400, 0x1555).
  e.run(@[byte 0xB8, 0x10, 0x00, 0xB8, 0x3E, 0x00, 0x0B,
    0xB0, 1, 0x3C])
  check e.gfx.fdotp > 0x400 and e.gfx.fdotp < 0x1555
  check e.gfx.moveVec == (0i32, 0i32)
  check (e.zones[1].pts[1].x, e.zones[1].pts[1].y) == (132i32, 0i32)
  check not e.zones[1].isTouched(1, axX)
  check not e.zones[1].isTouched(1, axY)

test "oblique freedom vector moves by the 16.16 move vector":
  # fv at 45 degrees against an x projection: F_dot_P = fv.x, so the
  # move vector is exactly (1.0, 1.0) and ALIGNRP slides p1 back to
  # x = 0 while dragging y by the same amount.
  var e = freshEngine()
  e.gfx.rp0 = 0
  e.run(@[byte 0xB8, 0x2D, 0x41, 0xB8, 0x2D, 0x41, 0x0B,
    0xB0, 1, 0x3C])
  check e.gfx.moveVec == (0x10000i32, 0x10000i32)
  check (e.zones[1].pts[1].x, e.zones[1].pts[1].y) == (0i32, -132i32)
  check e.zones[1].isTouched(1, axX)
  check e.zones[1].isTouched(1, axY)
