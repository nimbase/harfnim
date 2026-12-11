## A2 execution-core state tests: graphics, zones, stacks, definitions,
## programs, instance setup. Mirrors skrifa's unit tests where they
## exist (projection vectors, defmap accounting, program enter/leave).

import std/unittest

import harfnim
import harfnim/tt/fixed
import harfnim/tt/round
import harfnim/tt/errors
import harfnim/tt/graphics
import harfnim/tt/zone
import harfnim/tt/stack
import harfnim/tt/defs
import harfnim/tt/store
import harfnim/tt/program
import harfnim/tt/hintinstance
import harfnim/tt/tables

proc squareOutline(): GlyphOutline =
  var b = OutlineBuilder()
  discard b.collectInto(proc(cb: proc(op: DrawOp) {.closure.}): bool =
    cb(DrawOp(kind: moveTo, to: (0i32, 0i32)))
    cb(DrawOp(kind: lineTo, to: (400i32, 0i32)))
    cb(DrawOp(kind: lineTo, to: (400i32, 500i32)))
    cb(DrawOp(kind: lineTo, to: (0i32, 500i32)))
    cb(DrawOp(kind: closePath))
    true)
  b.finish()

proc expectKind(k: TtErrorKind, body: proc()) =
  try:
    body()
    check false
  except TtError as e:
    check e.kind == k

test "graphics defaults match the TrueType spec table":
  let g = defaultGraphics(67109, 16, smoothTarget(smNormal))
  check g.proj == (0x4000i32, 0i32)
  check g.freedom == (0x4000i32, 0i32)
  check g.fdotp == 0x4000
  check g.roundState.mode == rmGrid
  check g.roundState.period == 64
  check g.loopCounter == 1
  check g.rp0 == 0 and g.rp1 == 0 and g.rp2 == 0
  check g.backwardCompat
  check not g.isPedantic
  check g.retained.autoFlip
  check g.retained.cutin == 68
  check g.retained.deltaBase == 9
  check g.retained.deltaShift == 3
  check g.retained.minDistance == 64
  check not g.retained.scanControl

test "graphics reset keeps retained settings":
  var g = defaultGraphics(67109, 16, smoothTarget(smNormal))
  g.freedom = (0i32, 0x4000i32)
  g.loopCounter = 7
  g.rp1 = 3
  g.reset()
  check g.freedom == (0x4000i32, 0i32)
  check g.loopCounter == 1
  check g.rp1 == 0
  check g.retained.autoFlip
  check g.retained.scale == 67109

test "projection axes follow normalized vectors":
  var g = defaultGraphics(0, 0, smoothTarget(smNormal))
  g.proj = normalize14(1, 0)
  g.updateProjectionState()
  check g.projAxis == axX
  check g.proj == (0x4000i32, 0i32)
  g.proj = normalize14(0x4000, 0x4000)
  g.updateProjectionState()
  check g.projAxis == axBoth
  # One-axis projection subtracts coordinates.
  var gx = defaultGraphics(0, 0, smoothTarget(smNormal))
  gx.updateProjectionState()
  check gx.project((100i32, 100i32), (0i32, 0i32)) == 100
  check gx.project((0i32, 0i32), (100i32, 100i32)) == -100
  # Diagonal projection matches skrifa vectors.
  var gd = defaultGraphics(0, 0, smoothTarget(smNormal))
  gd.proj = normalize14(0x4000, 0x4000)
  gd.updateProjectionState()
  check gd.project((100i32, 100i32), (0i32, 0i32)) == 141
  check gd.project((42i32, 100i32), (100i32, 0i32)) == 30

test "zone build scales points and appends phantoms":
  let z = buildZone(squareOutline(), 83886, 83886, 0, 700, 0, 1000)
  check z.pts.len == 8
  check z.contours == @[3]
  check (z.pts[0].x, z.pts[0].y) == (0i32, 0i32)
  check (z.pts[1].x, z.pts[1].y) == (512i32, 0i32)
  check (z.pts[2].x, z.pts[2].y) == (512i32, 640i32)
  check (z.pts[3].x, z.pts[3].y) == (0i32, 640i32)
  for i in 0 .. 3:
    check z.pts[i].ox == z.pts[i].x
    check z.pts[i].oy == z.pts[i].y
    check z.pts[i].onCurve
  # Phantom points: pp0=(xMin-lsb,0), pp1=(+advance), pp2=(0,yMax),
  # pp3=(0,yMax-vadvance).
  check (z.pts[4].ux, z.pts[4].uy) == (0i32, 0i32)
  check (z.pts[5].ux, z.pts[5].uy) == (700i32, 0i32)
  check (z.pts[5].x, z.pts[5].y) == (896i32, 0i32)
  check (z.pts[6].ux, z.pts[6].uy) == (0i32, 500i32)
  check (z.pts[7].ux, z.pts[7].uy) == (0i32, -500i32)
  check (z.pts[7].x, z.pts[7].y) == (0i32, -640i32)

test "zone touch tracks per axis":
  var z = buildZone(squareOutline(), 65536, 65536, 0, 700, 0, 1000)
  check not z.isTouched(1, axX)
  z.touch(1, axX)
  check z.isTouched(1, axX)
  check not z.isTouched(1, axY)
  z.untouch(1, axX)
  check not z.isTouched(1, axBoth)
  expectKind(teInvalidPointIndex, proc() = discard z.isTouched(99, axX))

test "value stack push/pop limits":
  var s = newValueStack(4, true)
  for i in 0 .. 3:
    s.push(int32(i))
    check s.depth == i + 1
  expectKind(teValueStackOverflow, proc() = s.push(9))
  for i in countdown(3, 0):
    check s.pop() == int32(i)
  expectKind(teValueStackUnderflow, proc() = discard s.pop())
  # Non-pedantic underflow yields zero.
  var n = newValueStack(4, false)
  check n.pop() == 0
  n.dup()
  check n.depth == 1

test "value stack dup/swap/index/roll":
  var s = newValueStack(8, true)
  s.push(1); s.push(2); s.push(3)
  s.dup()
  check s.pop() == 3
  check s.pop() == 3
  s.push(10); s.push(20)
  s.swap()
  check s.pop() == 10
  check s.pop() == 20
  # [4, 10, 2, 1, 3]: CINDEX 3 copies values[1] over the top.
  var c = newValueStack(8, true)
  for v in [4i32, 10, 2, 1, 3]: c.push(v)
  c.copyIndex()
  check c.pop() == 10
  check c.pop() == 1
  # MINDEX 1 moves second-from-top to top: [4, 2, 1, 10].
  var m = newValueStack(8, true)
  for v in [4i32, 10, 2, 1, 3]: m.push(v)
  m.moveIndex()
  check m.pop() == 10
  check m.pop() == 1
  var r = newValueStack(8, true)
  for v in [1i32, 2, 3]: r.push(v)
  r.roll()
  check r.pop() == 1
  check r.pop() == 3
  check r.pop() == 2

test "call stack bounds":
  var s = CallStack()
  for i in 0 ..< maxCallDepth:
    s.pushCall(CallRecord(count: 1))
  expectKind(teCallStackOverflow,
    proc() = s.pushCall(CallRecord()))
  for i in 0 ..< maxCallDepth:
    discard s.popCall()
  expectKind(teCallStackUnderflow, proc() = discard s.popCall())

test "definition map dense/sparse/mixed":
  var dense = newDefMap(32, true)
  for i in 0 ..< 32:
    check dense.allocate(int32(i)) == i
  expectKind(teTooManyDefinitions, proc() = discard dense.allocate(33))
  expectKind(teInvalidDefinition, proc() = discard dense.lookup(33))
  var sparse = newDefMap(3, true)
  for k in [42i32, 88, 107]:
    discard sparse.allocate(k)
  for k in [42i32, 88, 107]:
    check sparse.lookup(k) >= 0
  var mixed = newDefMap(10, true)
  for k in [0i32, 1, 2, 3, 123456, -42, -5555, 5, 7]:
    discard mixed.allocate(k)
  for k in [0i32, 1, 2, 3, 123456, -42, -5555, 5, 7]:
    discard mixed.lookup(k)
  var frozen = newDefMap(4, false)
  expectKind(teDefinitionInGlyphProgram,
    proc() = discard frozen.allocate(1))

test "program enter/leave accounting":
  var st = newProgramState(@[0u8], @[1u8], @[2u8], tpGlyph)
  let cvDef = TtDef(start: 33, stop: 111, key: 1, program: 1,
    active: true)
  let fontDef = TtDef(start: 10, stop: 20, key: 0, program: 0,
    active: true)
  st.enterDef(cvDef, 1)
  check st.current == tpControl
  check st.pc == 33
  st.cursor.pc += 20
  st.enterDef(fontDef, 1)
  check st.current == tpFont
  check st.pc == 10
  st.leaveDef()
  check st.current == tpControl
  check st.pc == 53
  st.leaveDef()
  check st.current == tpGlyph

test "program loop call repeats definition":
  var st = newProgramState(@[0u8], @[0u8], @[0u8], tpGlyph)
  let d = TtDef(start: 10, stop: 20, key: 0, program: 0, active: true)
  st.enterDef(d, 3)
  for i in 0 ..< 3:
    check st.pc == 10
    st.cursor.pc += 22
    st.leaveDef()
  check st.current == tpGlyph

test "instance setup sizes buffers and scales cvt":
  var t = BytecodeTables()
  t.limits.maxFunctionDefs = 3
  t.limits.maxInstructionDefs = 2
  t.limits.maxStorage = 4
  t.limits.maxTwilightPoints = 5
  t.limits.maxStackElements = 16
  t.cvt = @[100i16, -100i16]
  let inst = setupInstance(t, 67109, 16, smoothTarget(smNormal))
  check inst.funcs.defs.len == 3
  check inst.instrs.defs.len == 2
  check inst.storage.vals.len == 4
  check inst.twilightPoints == 5
  check inst.maxStack == 16
  check inst.cvt.vals == @[102i32, -102i32]
  check inst.graphics.autoFlip
  check inst.graphics.cutin == 68
  check inst.graphics.deltaBase == 9
  check inst.graphics.minDistance == 64

test "projection state follows FreeType 2.15 Compute_Funcs":
  var g = defaultGraphics(67109, 16, smoothTarget(smNormal))
  check g.moveVec == (0x10000i32, 0i32)
  check g.freedomAxis == axX
  # Courier New 'W' at 9 ppem: F_dot_P rounds to -5313, inside the
  # +-0x1555 dead zone, so no movement at all.
  g.freedom = (-2693i32, 16161i32)
  g.proj = (16161i32, -2693i32)
  g.updateProjectionState()
  check g.fdotp == -5313
  check g.moveVec == (0i32, 0i32)
  check g.freedomAxis == axBoth
  # Near-collinear (F_dot_P >= 0x3FFE) takes the plain axis move even
  # though the projection is slightly off-axis.
  g.freedom = (0x4000i32, 0i32)
  g.proj = (16383i32, 181i32)
  g.updateProjectionState()
  check g.fdotp == 16383
  check g.moveVec == (0x10000i32, 0i32)
  check g.freedomAxis == axX
  # General case: fv * 0x10000 / F_dot_P, truncated toward zero.
  g.freedom = (6270i32, 15137i32)
  g.proj = (0x4000i32, 0i32)
  g.updateProjectionState()
  check g.fdotp == 6270
  check g.moveVec == (0x10000i32, int32(15137i64 * 0x10000 div 6270))
  # Anti-parallel stays in the general branch with a negative step.
  g.freedom = (0x4000i32, 0i32)
  g.proj = (-0x4000i32, 0i32)
  g.updateProjectionState()
  check g.moveVec == (-0x10000i32, 0i32)
  check g.freedomAxis == axBoth
