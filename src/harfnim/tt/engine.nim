## TrueType bytecode dispatch loop and interpreter state (Phase A3).
##
## Ports skrifa `outline/glyf/hint/engine/{mod,dispatch}.rs`: the
## `TtEngine` object (program + graphics + definitions + CVT + storage
## + value stack + twilight/glyph zones + variation coordinates), the
## bytecode decoder (PUSHB/W, NPUSHB/W inline operands), the run loop
## with work budgets, and program setup per program kind.
##
## Opcode implementations live in `engineops.nim` (same engine type).
## Point movement follows FreeType gating exactly, including backward
## compatibility suppression of horizontal/vertical moves.
##
## Simplifications vs skrifa (documented, revisit with ClearType work):
## - `nativeClearnessX` is always false: no ClearType-enhanced target
##   exists in this codebase yet, so ROUND/MDRP/MIRP/MDAP/MIAP take the
##   classic path and GETINFO reports no native-ClearType-only bits.
## - `GETINFO` symmetric-smoothing bit follows the target flag alone.

import ./errors
import ./fixed
import ./round
import ./graphics
import ./zone
import ./stack
import ./defs
import ./store
import ./program
import ./hintinstance
import ../autohint/types

const maxRunInstructions* = 1_000_000
  ## Cap on decoded instructions per `run` (mirrors skrifa
  ## `MAX_RUN_INSTRUCTIONS`, itself from FreeType config).

type
  TtEngine* = object
    prog*: TtProgramState
    gfx*: TtGraphics
    funcs*: DefMap
    instrs*: DefMap
    cvt*: TtCvt
    stor*: TtStorage
    stack*: ValueStack
    zones*: array[2, TtZone]
      ## 0 = twilight, 1 = glyph (indexed by the zp0/zp1/zp2 pointers).
    axisCount*: int
    coords*: seq[int32]
      ## Normalized variation coordinates (2.14) for GETVARIATION.
    backwardJumps*: int
    loopCalls*: int
    skipped*: int

proc newEngine*(inst: TtInstance, fontCode, cvCode,
    glyphCode: seq[uint8], axisCount = 0,
    coords: seq[int32] = @[]): TtEngine =
  ## Builds an engine from a per-size instance (buffer sizing from
  ## `maxp`, scaled CVT) plus the three program bytecodes. Zones start
  ## empty; install the glyph zone with `setGlyphZone` before running a
  ## glyph program.
  result.funcs = inst.funcs
  result.instrs = inst.instrs
  result.cvt = inst.cvt
  result.stor = inst.storage
  result.gfx = defaultGraphics(inst.graphics.scale,
    inst.graphics.ppem, inst.graphics.target)
  let stackCap = max(inst.maxStack, 32)
  result.stack = newValueStack(stackCap, false)
  result.zones[0] = TtZone(pts: newSeq[TtPoint](inst.twilightPoints))
  result.zones[1] = TtZone()
  result.prog = newProgramState(fontCode, cvCode, glyphCode, tpFont)
  result.axisCount = axisCount
  result.coords = coords

proc setGlyphZone*(e: var TtEngine, z: TtZone) =
  ## Installs the scaled glyph zone (with FreeType phantoms appended)
  ## for the next glyph-program run.
  e.zones[1] = z

proc setPedantic*(e: var TtEngine, pedantic: bool) =
  e.gfx.isPedantic = pedantic
  e.stack.pedantic = pedantic

proc loopLimit*(e: TtEngine): int =
  ## Execution budget for backward jumps and loop calls, mirroring
  ## skrifa `WorkBudget::new` (itself from FreeType).
  let cvtLen = e.cvt.len
  let n = e.zones[1].pts.len
  if n == 0:
    300 + 22 * cvtLen
  else:
    max(n * 10, 50) + max(cvtLen div 10, 50)

proc doingBackwardJump(e: var TtEngine, insPc, op: int) =
  inc e.backwardJumps
  if e.backwardJumps > e.loopLimit:
    raise failAt(teExceededExecutionBudget, insPc, op,
      ord(e.prog.current))

proc doingLoopCall(e: var TtEngine, count, insPc, op: int) =
  e.loopCalls += count
  if e.loopCalls > e.loopLimit:
    raise failAt(teExceededExecutionBudget, insPc, op,
      ord(e.prog.current))

proc skippingInstruction(e: var TtEngine, atPc: int) =
  inc e.skipped
  if e.skipped > maxRunInstructions:
    raise failAt(teExceededExecutionBudget, atPc, -1,
      ord(e.prog.current))

proc reset*(e: var TtEngine, prog: TtProgram, pedantic: bool) =
  ## Prepares a program run: fresh cursor and call stack, per-glyph
  ## graphics (keeping retained settings), pedantic flags, zeroed
  ## budgets, and the program-kind setup from skrifa `Engine::reset`.
  e.prog.resetProgram(prog)
  e.gfx.reset()
  e.setPedantic(pedantic)
  e.backwardJumps = 0
  e.loopCalls = 0
  e.skipped = 0
  case prog
  of tpFont:
    e.funcs.reset()
    e.instrs.reset()
  of tpControl:
    e.gfx.backwardCompat = false
  of tpGlyph:
    if (e.gfx.retained.instructControl and 2) != 0:
      e.gfx.resetRetained()
    if e.gfx.retained.target.preserveLinear():
      e.gfx.backwardCompat = true
    elif e.gfx.retained.target.isSmooth() and not e.gfx.retained.target.isFull():
      e.gfx.backwardCompat =
        (e.gfx.retained.instructControl and 4) == 0
    else:
      e.gfx.backwardCompat = false
  # skrifa `GraphicsState::reset` restores zone pointers to Glyph.
  e.gfx.zp0 = zpGlyph
  e.gfx.zp1 = zpGlyph
  e.gfx.zp2 = zpGlyph

# ------------------------------------------------------------------
# Decoder: opcode lengths mirror read-fonts `OPCODE_LENGTHS`
# (1 fixed; PUSHB/PUSHW fixed-inline; NPUSHB/NPUSHW count-prefixed).
# ------------------------------------------------------------------

proc opFixedLen(op: int): int =
  if op == 0x40: -1
  elif op == 0x41: -2
  elif op >= 0xB0 and op <= 0xB7: 2 + (op - 0xB0)
  elif op >= 0xB8 and op <= 0xBF: 3 + 2 * (op - 0xB8)
  else: 1

proc decodeOps(code: openArray[uint8], first, n, size: int, insPc,
    prog: int): seq[int32] =
  result = newSeq[int32](n)
  for i in 0 ..< n:
    let off = first + i * size
    if size == 1:
      result[i] = int32(code[off])
    else:
      let u = int(code[off]) shl 8 or int(code[off + 1])
      result[i] = if u >= 0x8000: int32(u - 0x10000) else: int32(u)

proc decodeAt*(code: openArray[uint8], pc, insPc,
    prog: int): tuple[op, nextPc: int, ops: seq[int32]] =
  ## Decodes one instruction at `pc` (which must hold the opcode
  ## byte). Returns the raw opcode, the offset past the instruction,
  ## and any inline PUSH operands. Truncation faults with
  ## `teUnexpectedEndOfBytecode`, like skrifa `Decoder::decode`.
  if pc < 0 or pc >= code.len:
    raise failAt(teUnexpectedEndOfBytecode, insPc, -1, prog)
  let op = int(code[pc])
  let L = opFixedLen(op)
  if L == 1:
    return (op, pc + 1, @[])
  if L > 1:
    if pc + L > code.len:
      raise failAt(teUnexpectedEndOfBytecode, insPc, op, prog)
    let size = if op >= 0xB8: 2 else: 1
    let n = (L - 1) div size
    return (op, pc + L, decodeOps(code, pc + 1, n, size, insPc, prog))
  if pc + 1 >= code.len:
    raise failAt(teUnexpectedEndOfBytecode, insPc, op, prog)
  let n = int(code[pc + 1])
  let size = if L == -1: 1 else: 2
  let total = 2 + n * size
  if pc + total > code.len:
    raise failAt(teUnexpectedEndOfBytecode, insPc, op, prog)
  (op, pc + total, decodeOps(code, pc + 2, n, size, insPc, prog))

proc decodeNextOp(e: var TtEngine): int =
  ## Decodes and consumes the next opcode while scanning for control
  ## flow targets (IF/ELSE) or definitions (FDEF/IDEF), charging the
  ## skip budget exactly like skrifa `decode_next_opcode`.
  let pc = e.prog.cursor.pc
  let code = e.prog.cursor.code
  if pc < 0 or pc >= code.len:
    raise failAt(teUnexpectedEndOfBytecode, pc, -1,
      ord(e.prog.current))
  let op = int(code[pc])
  let (_, nextPc, _) = decodeAt(code, pc, pc, ord(e.prog.current))
  e.prog.cursor.pc = nextPc
  e.skippingInstruction(pc)
  op

# ------------------------------------------------------------------
# Zone / point helpers used by every outline opcode.
# ------------------------------------------------------------------

proc checkZp(zp: int, insPc, op, prog: int) =
  if zp != zpTwilight and zp != zpGlyph:
    raise failAt(teInvalidZoneIndex, insPc, op, prog)

proc zoneLen(e: TtEngine, zp: int): int =
  e.zones[zp].pts.len

proc inBounds*(e: TtEngine, pairs: openArray[(int, int)]): bool =
  for (zp, ix) in pairs:
    if zp < 0 or zp > 1 or ix < 0 or ix >= e.zones[zp].pts.len:
      return false
  true

proc wabs(a: int32): int32 =
  if a < 0: wneg(a) else: a

proc movePoint*(e: var TtEngine, zp, ix: int, dist: int32) =
  ## Moves a scaled point along the freedom vector with FreeType
  ## backward-compatibility gating (ports `GraphicsState::move_point`).
  e.zones[zp].checkPoint(ix)
  let backCompat = e.gfx.backwardCompat
  let bothIup = e.gfx.didIupX and e.gfx.didIupY
  case e.gfx.freedomAxis
  of axX:
    if not backCompat:
      e.zones[zp].pts[ix].x = wadd(e.zones[zp].pts[ix].x, dist)
    e.zones[zp].touch(ix, axX)
  of axY:
    if not (backCompat and bothIup):
      e.zones[zp].pts[ix].y = wadd(e.zones[zp].pts[ix].y, dist)
    e.zones[zp].touch(ix, axY)
  of axBoth:
    # FreeType `Direct_Move`: an axis whose move-vector component is
    # zero (including near-orthogonal vectors) is neither moved nor
    # touched.
    let mv = e.gfx.moveVec
    let horizontal = e.gfx.proj.y == 0
    if mv.x != 0:
      if not backCompat or horizontal:
        let dd = mulFix(dist, mv.x)
        e.zones[zp].pts[ix].x = wadd(e.zones[zp].pts[ix].x, dd)
      e.zones[zp].touch(ix, axX)
    if mv.y != 0:
      if not (backCompat and bothIup) or horizontal:
        let dd = mulFix(dist, mv.y)
        e.zones[zp].pts[ix].y = wadd(e.zones[zp].pts[ix].y, dd)
      e.zones[zp].touch(ix, axY)

proc moveOriginal(e: var TtEngine, zp, ix: int, dist: int32) =
  ## Moves an original (pre-instruction) point, no touch or gating
  ## (ports `GraphicsState::move_original`).
  e.zones[zp].checkPoint(ix)
  case e.gfx.freedomAxis
  of axX:
    e.zones[zp].pts[ix].ox = wadd(e.zones[zp].pts[ix].ox, dist)
  of axY:
    e.zones[zp].pts[ix].oy = wadd(e.zones[zp].pts[ix].oy, dist)
  of axBoth:
    let mv = e.gfx.moveVec
    if mv.x != 0:
      e.zones[zp].pts[ix].ox =
        wadd(e.zones[zp].pts[ix].ox, mulFix(dist, mv.x))
    if mv.y != 0:
      e.zones[zp].pts[ix].oy =
        wadd(e.zones[zp].pts[ix].oy, mulFix(dist, mv.y))

proc moveZp2(e: var TtEngine, ix: int, dx, dy: int32, doTouch: bool) =
  ## SHP/SHC/SHZ/SHPIX displacement helper (ports `move_zp2_point`).
  let zp = e.gfx.zp2
  e.zones[zp].checkPoint(ix)
  let backCompat = e.gfx.backwardCompat
  let bothIup = e.gfx.didIupX and e.gfx.didIupY
  let fv = e.gfx.freedom
  if fv.x != 0:
    if not backCompat:
      e.zones[zp].pts[ix].x = wadd(e.zones[zp].pts[ix].x, dx)
    if doTouch:
      e.zones[zp].touch(ix, axX)
  if fv.y != 0:
    if not (backCompat and bothIup):
      e.zones[zp].pts[ix].y = wadd(e.zones[zp].pts[ix].y, dy)
    if doTouch:
      e.zones[zp].touch(ix, axY)

proc pointDisplacement(e: var TtEngine,
    rawOp: int): tuple[zone, ix: int, dx, dy: int32] =
  ## Reference-point shift for SHP/SHC/SHZ (ports `point_displacement`).
  let (zp, rix) =
    if (rawOp and 1) != 0: (e.gfx.zp0, e.gfx.rp1)
    else: (e.gfx.zp1, e.gfx.rp2)
  e.zones[zp].checkPoint(rix)
  let p = e.zones[zp].pts[rix]
  let dist = e.gfx.project((p.x, p.y), (p.ox, p.oy))
  let mv = e.gfx.moveVec
  (zp, rix, mulFix(dist, mv.x), mulFix(dist, mv.y))

proc projPt(e: TtEngine, zp, ix: int): tuple[x, y: int32] =
  e.zones[zp].checkPoint(ix)
  let p = e.zones[zp].pts[ix]
  (p.x, p.y)

proc origPt(e: TtEngine, zp, ix: int): tuple[x, y: int32] =
  e.zones[zp].checkPoint(ix)
  let p = e.zones[zp].pts[ix]
  (p.ox, p.oy)

proc unscaledPt(e: TtEngine, zp, ix: int): tuple[x, y: int32] =
  ## Unscaled font units; the twilight zone has none and reads (0,0),
  ## mirroring skrifa `Zone::unscaled`.
  if zp == zpTwilight or ix < 0 or ix >= e.zones[zp].pts.len:
    (0i32, 0i32)
  else:
    let p = e.zones[zp].pts[ix]
    (p.ux, p.uy)

proc nativeCleartypeX(e: TtEngine): bool =
  ## Always false: no ClearType-enhanced target exists here yet, so
  ## ROUND/MDRP/MIRP/MDAP/MIAP take the classic path (see module docs).
  false

# ------------------------------------------------------------------
# Stack + pushing data (ports engine/stack.rs).
# ------------------------------------------------------------------

proc opDup(e: var TtEngine) = e.stack.dup()
proc opPop(e: var TtEngine) = discard e.stack.pop()
proc opClear(e: var TtEngine) = e.stack.clear()
proc opSwap(e: var TtEngine) = e.stack.swap()

proc opDepth(e: var TtEngine) =
  e.stack.push(int32(e.stack.len))

proc opCindex(e: var TtEngine) = e.stack.copyIndex()
proc opMindex(e: var TtEngine) = e.stack.moveIndex()
proc opRoll(e: var TtEngine) = e.stack.roll()

proc opPush(e: var TtEngine, ops: seq[int32]) =
  e.stack.pushOps(ops)

# ------------------------------------------------------------------
# Control flow (ports engine/control_flow.rs).
# ------------------------------------------------------------------

proc opIf(e: var TtEngine) =
  if e.stack.pop() == 0:
    var nest = 1
    var done = false
    while not done:
      let op = e.decodeNextOp()
      case op
      of 0x58: inc nest
      of 0x1B:
        if nest == 1: done = true
      of 0x59:
        dec nest
        if nest == 0: done = true
      else: discard

proc opElse(e: var TtEngine) =
  var nest = 1
  while nest != 0:
    let op = e.decodeNextOp()
    if op == 0x58: inc nest
    elif op == 0x59: dec nest

proc opEif(e: var TtEngine) = discard

proc doJump(e: var TtEngine, test: bool, insPc, op: int) =
  # Offset is relative to the jump instruction itself while the cursor
  # already points past it, hence the -1 (ports `do_jump`).
  let off = wsub(e.stack.pop(), 1)
  if test:
    if off < 0:
      if off == -1:
        raise failAt(teInvalidJump, insPc, op, ord(e.prog.current))
      e.doingBackwardJump(insPc, op)
    e.prog.cursor.pc = e.prog.cursor.pc + int(off)

proc opJmpr(e: var TtEngine, insPc, op: int) = e.doJump(true, insPc, op)

proc opJrot(e: var TtEngine, insPc, op: int) =
  let c = e.stack.pop()
  e.doJump(c != 0, insPc, op)

proc opJrof(e: var TtEngine, insPc, op: int) =
  let c = e.stack.pop()
  e.doJump(c == 0, insPc, op)

# ------------------------------------------------------------------
# Definitions (ports engine/definition.rs).
# ------------------------------------------------------------------

const maxDefSize = 0xFFFF

proc doDef(e: var TtEngine, isFunc: bool, key: int32, insPc, op: int) =
  if e.prog.initial == tpGlyph:
    raise failAt(teDefinitionInGlyphProgram, insPc, op,
      ord(e.prog.current))
  let slot =
    if isFunc: e.funcs.allocate(key)
    else: e.instrs.allocate(key)
  let start = e.prog.cursor.pc
  let code = e.prog.cursor.code
  while e.prog.cursor.pc < code.len:
    let dpc = e.prog.cursor.pc
    let (dop, dnpc, _) = decodeAt(code, dpc, dpc,
      ord(e.prog.current))
    e.prog.cursor.pc = dnpc
    if dop == 0x2C or dop == 0x89:
      raise failAt(teNestedDefinition, dpc, dop,
        ord(e.prog.current))
    elif dop == 0x2D:
      if e.gfx.isPedantic and dnpc - start > maxDefSize:
        if isFunc: e.funcs.defs[slot].active = false
        else: e.instrs.defs[slot].active = false
        raise failAt(teDefinitionTooLarge, dpc, dop,
          ord(e.prog.current))
      let d = TtDef(start: start, stop: dnpc, key: key,
        program: ord(e.prog.current), active: true)
      if isFunc: e.funcs.defs[slot] = d
      else: e.instrs.defs[slot] = d
      return
  raise failAt(teUnexpectedEndOfBytecode, e.prog.cursor.pc, -1,
    ord(e.prog.current))

proc opFdef(e: var TtEngine, insPc, op: int) =
  let f = e.stack.pop()
  e.doDef(true, f, insPc, op)

proc opIdef(e: var TtEngine, insPc, op: int) =
  let oc = e.stack.pop()
  e.doDef(false, oc, insPc, op)

proc opEndf(e: var TtEngine) = e.prog.leaveDef()

proc doCallFunc(e: var TtEngine, count: int, key: int32, insPc, op: int) =
  if count == 0:
    return
  var slot = -1
  try:
    slot = e.funcs.lookup(key)
  except TtError as err:
    err.pc = insPc
    err.opcode = op
    err.program = ord(e.prog.current)
    raise
  e.prog.enterDef(e.funcs.defs[slot], count)

proc opCall(e: var TtEngine, insPc, op: int) =
  let f = e.stack.pop()
  e.doCallFunc(1, f, insPc, op)

proc opLoopcall(e: var TtEngine, insPc, op: int) =
  let f = e.stack.pop()
  let count = e.stack.pop()
  if count > 0:
    e.doingLoopCall(int(count), insPc, op)
    e.doCallFunc(int(count), f, insPc, op)

proc opUnknown(e: var TtEngine, rawOp, insPc: int) =
  ## Falls back to an IDEF-defined instruction, else reports the
  ## unhandled opcode (ports `op_unknown`).
  var slot = -1
  try:
    slot = e.instrs.lookup(int32(rawOp))
  except TtError:
    raise failAt(teUnhandledOpcode, insPc, rawOp,
      ord(e.prog.current))
  e.prog.enterDef(e.instrs.defs[slot], 1)

# ------------------------------------------------------------------
# Reading and writing data (ports engine/data.rs).
# ------------------------------------------------------------------

proc opGc(e: var TtEngine, rawOp: int) =
  let p = e.stack.popUsize()
  if not e.gfx.isPedantic and not e.inBounds([(e.gfx.zp2, p)]):
    e.stack.push(0)
    return
  let v =
    if (rawOp and 1) != 0:
      e.gfx.dualProject(e.origPt(e.gfx.zp2, p), (0i32, 0i32))
    else:
      e.gfx.project(e.projPt(e.gfx.zp2, p), (0i32, 0i32))
  e.stack.push(v)

proc opScfs(e: var TtEngine) =
  let value = e.stack.pop()
  let p = e.stack.popUsize()
  let proj = e.gfx.project(e.projPt(e.gfx.zp2, p), (0i32, 0i32))
  e.movePoint(e.gfx.zp2, p, wsub(value, proj))
  if e.gfx.zp2 == zpTwilight:
    let pt = e.zones[zpTwilight].pts[p]
    e.zones[zpTwilight].pts[p].ox = pt.x
    e.zones[zpTwilight].pts[p].oy = pt.y

proc opMd(e: var TtEngine, rawOp: int) =
  let p1 = e.stack.popUsize()
  let p2 = e.stack.popUsize()
  if not e.gfx.isPedantic and
      not e.inBounds([(e.gfx.zp0, p2), (e.gfx.zp1, p1)]):
    e.stack.push(0)
    return
  let dist =
    if (rawOp and 1) != 0:
      e.gfx.project(e.projPt(e.gfx.zp0, p2),
        e.projPt(e.gfx.zp1, p1))
    elif e.gfx.zp0 == zpTwilight or e.gfx.zp1 == zpTwilight:
      e.gfx.dualProject(e.origPt(e.gfx.zp0, p2),
        e.origPt(e.gfx.zp1, p1))
    else:
      fixedMul(e.gfx.dualProjectUnscaled(
        e.unscaledPt(e.gfx.zp0, p2), e.unscaledPt(e.gfx.zp1, p1)),
        e.gfx.unscaledToPixels())
  e.stack.push(dist)

proc opMppem(e: var TtEngine) =
  e.stack.push(e.gfx.retained.ppem)

proc opMps(e: var TtEngine) =
  # FreeType derives point size as ppem*64 (72dpi assumption baked
  # into skrifa); saturate instead of overflowing.
  let ppem = e.gfx.retained.ppem
  e.stack.push(if ppem > high(int32) div 64: high(int32)
    else: ppem * 64)

# ------------------------------------------------------------------
# Storage area + CVT (ports engine/storage.rs, engine/cvt.rs).
# ------------------------------------------------------------------

proc opRs(e: var TtEngine) =
  let loc = e.stack.popUsize()
  var v = 0i32
  try:
    v = e.stor.get(loc)
  except TtError:
    if e.gfx.isPedantic:
      raise
  e.stack.push(v)

proc opWs(e: var TtEngine) =
  let value = e.stack.pop()
  let loc = e.stack.popUsize()
  try:
    e.stor.set(loc, value)
  except TtError:
    if e.gfx.isPedantic:
      raise

proc opRcvt(e: var TtEngine) =
  let loc = e.stack.popUsize()
  var v = 0i32
  try:
    v = e.cvt.get(loc)
  except TtError:
    if e.gfx.isPedantic:
      raise
  e.stack.push(v)

proc opWcvtp(e: var TtEngine) =
  let value = e.stack.pop()
  let loc = e.stack.popUsize()
  try:
    e.cvt.set(loc, value)
  except TtError:
    if e.gfx.isPedantic:
      raise

proc opWcvtf(e: var TtEngine) =
  let value = e.stack.pop()
  let loc = e.stack.popUsize()
  try:
    e.cvt.set(loc, fixedMul(value, e.gfx.retained.scale))
  except TtError:
    if e.gfx.isPedantic:
      raise

# ------------------------------------------------------------------
# Graphics state (ports engine/graphics.rs).
# ------------------------------------------------------------------

proc opSvtca(e: var TtEngine, rawOp: int) =
  let x = int32((rawOp and 1) shl 14)
  let y = x xor 0x4000i32
  if rawOp < 4:
    e.gfx.proj = (x, y)
    e.gfx.dualProj = (x, y)
  if (rawOp and 2) == 0:
    e.gfx.freedom = (x, y)
  e.gfx.updateProjectionState()

proc lineVector(p1, p2: tuple[x, y: int32],
    parallel: bool): tuple[x, y: int32] =
  var a = wsub(p1.x, p2.x)
  var b = wsub(p1.y, p2.y)
  if a == 0 and b == 0:
    a = 0x4000
  elif not parallel:
    let c = b
    b = a
    a = wneg(c)
  let n = normalize14(a, b)
  (n.x, n.y)

proc opSvtl(e: var TtEngine, rawOp: int) =
  let ix1 = e.stack.popUsize()
  let ix2 = e.stack.popUsize()
  let parallel = (rawOp and 1) == 0
  let p1 = e.projPt(e.gfx.zp1, ix2)
  let p2 = e.projPt(e.gfx.zp2, ix1)
  let v = lineVector(p1, p2, parallel)
  if rawOp < 8:
    e.gfx.proj = v
    e.gfx.dualProj = v
  else:
    e.gfx.freedom = v
  e.gfx.updateProjectionState()

proc opSfvtpv(e: var TtEngine) =
  e.gfx.freedom = e.gfx.proj
  e.gfx.updateProjectionState()

proc opSdpvtl(e: var TtEngine, rawOp: int) =
  let ix1 = e.stack.popUsize()
  let ix2 = e.stack.popUsize()
  let parallel = (rawOp and 1) == 0
  let o1 = e.origPt(e.gfx.zp1, ix2)
  let o2 = e.origPt(e.gfx.zp2, ix1)
  e.gfx.dualProj = lineVector(o1, o2, parallel)
  let p1 = e.projPt(e.gfx.zp1, ix2)
  let p2 = e.projPt(e.gfx.zp2, ix1)
  e.gfx.proj = lineVector(p1, p2, parallel)
  e.gfx.updateProjectionState()

proc trunc16(v: int32): int32 =
  int32(cast[int16](v))

proc opSpvfs(e: var TtEngine) =
  let y = trunc16(e.stack.pop())
  let x = trunc16(e.stack.pop())
  let v =
    if x == 0 and y == 0: e.gfx.proj
    else:
      let n = normalize14(x, y)
      (n.x, n.y)
  e.gfx.proj = v
  e.gfx.dualProj = v
  e.gfx.updateProjectionState()

proc opSfvfs(e: var TtEngine) =
  let y = trunc16(e.stack.pop())
  let x = trunc16(e.stack.pop())
  e.gfx.freedom =
    if x == 0 and y == 0: e.gfx.freedom
    else:
      let n = normalize14(x, y)
      (n.x, n.y)
  e.gfx.updateProjectionState()

proc opGpv(e: var TtEngine) =
  e.stack.push(e.gfx.proj.x)
  e.stack.push(e.gfx.proj.y)

proc opGfv(e: var TtEngine) =
  e.stack.push(e.gfx.freedom.x)
  e.stack.push(e.gfx.freedom.y)

proc opSrp0(e: var TtEngine) = e.gfx.rp0 = e.stack.popUsize()
proc opSrp1(e: var TtEngine) = e.gfx.rp1 = e.stack.popUsize()
proc opSrp2(e: var TtEngine) = e.gfx.rp2 = e.stack.popUsize()

proc setZp(e: var TtEngine, which: int, insPc, op: int) =
  let n = e.stack.pop()
  checkZp(int(n), insPc, op, ord(e.prog.current))
  case which
  of 0: e.gfx.zp0 = int(n)
  of 1: e.gfx.zp1 = int(n)
  else: e.gfx.zp2 = int(n)

proc opSzp0(e: var TtEngine, insPc, op: int) = e.setZp(0, insPc, op)
proc opSzp1(e: var TtEngine, insPc, op: int) = e.setZp(1, insPc, op)
proc opSzp2(e: var TtEngine, insPc, op: int) = e.setZp(2, insPc, op)

proc opSzps(e: var TtEngine, insPc, op: int) =
  let n = e.stack.pop()
  checkZp(int(n), insPc, op, ord(e.prog.current))
  e.gfx.zp0 = int(n)
  e.gfx.zp1 = int(n)
  e.gfx.zp2 = int(n)

proc opRthg(e: var TtEngine) = e.gfx.roundState.mode = rmHalfGrid
proc opRtg(e: var TtEngine) = e.gfx.roundState.mode = rmGrid
proc opRtdg(e: var TtEngine) = e.gfx.roundState.mode = rmDoubleGrid
proc opRdtg(e: var TtEngine) = e.gfx.roundState.mode = rmDownToGrid
proc opRutg(e: var TtEngine) = e.gfx.roundState.mode = rmUpToGrid
proc opRoff(e: var TtEngine) = e.gfx.roundState.mode = rmOff

proc superRound(e: var TtEngine, gridPeriod, selector: int32) =
  var rs = e.gfx.roundState
  let period =
    case selector and 0xC0i32
    of 0: gridPeriod div 2
    of 0x40: gridPeriod
    of 0x80: gridPeriod * 2
    else: gridPeriod
  let phase =
    case selector and 0x30i32
    of 0: 0i32
    of 0x10: period div 4
    of 0x20: period div 2
    else: period * 3 div 4
  let threshold =
    if (selector and 0x0Fi32) == 0: period - 1
    else: ((selector and 0x0Fi32) - 4) * period div 8
  rs.period = period shr 8
  rs.phase = phase shr 8
  rs.threshold = threshold shr 8
  e.gfx.roundState = rs

proc opSround(e: var TtEngine) =
  let n = e.stack.pop()
  e.superRound(0x4000, n)
  e.gfx.roundState.mode = rmSuper

proc opS45round(e: var TtEngine) =
  let n = e.stack.pop()
  e.superRound(0x2D41, n)
  e.gfx.roundState.mode = rmSuper45

proc opSloop(e: var TtEngine, insPc, op: int) =
  let n = e.stack.pop()
  if n < 0:
    raise failAt(teNegativeLoopCounter, insPc, op,
      ord(e.prog.current))
  e.gfx.loopCounter = min(int(n), 0xFFFF)

proc opSmd(e: var TtEngine) =
  e.gfx.retained.minDistance = e.stack.pop()

proc opInstctrl(e: var TtEngine) =
  let sel = cast[uint32](e.stack.pop())
  let val = cast[uint32](e.stack.pop())
  if sel < 1 or sel > 3:
    return
  let flag = 1u32 shl (sel - 1)
  if val != 0 and val != flag:
    return
  if sel == 3 and e.gfx.retained.target.preserveLinear():
    return
  if e.prog.initial == tpControl:
    var ic = e.gfx.retained.instructControl
    ic = ic and (not int(flag and 0xFFu32))
    ic = ic or int(val and 0xFFu32)
    e.gfx.retained.instructControl = ic
  elif e.prog.initial == tpGlyph and sel == 3 and not e.gfx.retained.target.isFull():
    e.gfx.backwardCompat = val != 4

proc opScanctrl(e: var TtEngine) =
  let n = e.stack.pop()
  let threshold = n and 0xFFi32
  case threshold
  of 0xFF:
    e.gfx.retained.scanControl = true
  of 0:
    e.gfx.retained.scanControl = false
  else:
    let ppem = e.gfx.retained.ppem
    if (n and 0x100i32) != 0 and ppem <= threshold:
      e.gfx.retained.scanControl = true
    if (n and 0x200i32) != 0 and e.gfx.retained.isRotated:
      e.gfx.retained.scanControl = true
    if (n and 0x400i32) != 0 and e.gfx.retained.isStretched:
      e.gfx.retained.scanControl = true
    if (n and 0x800i32) != 0 and ppem > threshold:
      e.gfx.retained.scanControl = false
    if (n and 0x1000i32) != 0 and e.gfx.retained.isRotated:
      e.gfx.retained.scanControl = false
    if (n and 0x2000i32) != 0 and e.gfx.retained.isStretched:
      e.gfx.retained.scanControl = false

proc opScantype(e: var TtEngine) =
  e.gfx.retained.scanType = e.stack.pop() and 0xFFFFi32

proc opScvtci(e: var TtEngine) =
  e.gfx.retained.cutin = e.stack.pop()

proc opSswci(e: var TtEngine) =
  e.gfx.retained.singleWidthCutin = e.stack.pop()

proc opSsw(e: var TtEngine) =
  let n = e.stack.pop()
  e.gfx.retained.singleWidth = fixedMul(n, e.gfx.retained.scale)

proc opFlipon(e: var TtEngine) = e.gfx.retained.autoFlip = true
proc opFlipoff(e: var TtEngine) = e.gfx.retained.autoFlip = false

proc opSangw(e: var TtEngine) = discard e.stack.pop()

proc opSdb(e: var TtEngine) =
  e.gfx.retained.deltaBase = int(e.stack.pop() and 0xFFFFi32)

proc opSds(e: var TtEngine, insPc, op: int) =
  let n = e.stack.pop()
  if n < 0 or n > 6:
    raise failAt(teInvalidStackValue, insPc, op,
      ord(e.prog.current))
  e.gfx.retained.deltaShift = int(n)

# ------------------------------------------------------------------
# Logical functions (ports engine/logical.rs).
# ------------------------------------------------------------------

proc opLt(e: var TtEngine) =
  e.stack.applyBinary(proc(a, b: int32): int32 = int32(ord(a < b)))

proc opLteq(e: var TtEngine) =
  e.stack.applyBinary(proc(a, b: int32): int32 = int32(ord(a <= b)))

proc opGt(e: var TtEngine) =
  e.stack.applyBinary(proc(a, b: int32): int32 = int32(ord(a > b)))

proc opGteq(e: var TtEngine) =
  e.stack.applyBinary(proc(a, b: int32): int32 = int32(ord(a >= b)))

proc opEq(e: var TtEngine) =
  e.stack.applyBinary(proc(a, b: int32): int32 = int32(ord(a == b)))

proc opNeq(e: var TtEngine) =
  e.stack.applyBinary(proc(a, b: int32): int32 = int32(ord(a != b)))

proc opOdd(e: var TtEngine) =
  let rs = e.gfx.roundState
  e.stack.applyUnary(
    proc(a: int32): int32 = int32(ord((roundDist(rs, a) and 64i32) == 64i32)))

proc opEven(e: var TtEngine) =
  let rs = e.gfx.roundState
  e.stack.applyUnary(
    proc(a: int32): int32 = int32(ord((roundDist(rs, a) and 64i32) == 0i32)))

proc opAnd(e: var TtEngine) =
  e.stack.applyBinary(
    proc(a, b: int32): int32 = int32(ord(a != 0 and b != 0)))

proc opOr(e: var TtEngine) =
  e.stack.applyBinary(
    proc(a, b: int32): int32 = int32(ord(a != 0 or b != 0)))

proc opNot(e: var TtEngine) =
  e.stack.applyUnary(proc(a: int32): int32 = int32(ord(a == 0)))

# ------------------------------------------------------------------
# Arithmetic (ports engine/arith.rs).
# ------------------------------------------------------------------

proc opAdd(e: var TtEngine) =
  e.stack.applyBinary(proc(a, b: int32): int32 = wadd(a, b))

proc opSub(e: var TtEngine) =
  e.stack.applyBinary(proc(a, b: int32): int32 = wsub(a, b))

proc opDiv(e: var TtEngine) =
  e.stack.applyBinary(proc(a, b: int32): int32 =
    if b == 0: raise ttFail(teDivideByZero)
    else: mulDivNoRound(a, 64, b))

proc opMul(e: var TtEngine) =
  e.stack.applyBinary(proc(a, b: int32): int32 = mulDiv(a, b, 64))

proc opAbs(e: var TtEngine) =
  e.stack.applyUnary(proc(a: int32): int32 = wabs(a))

proc opNeg(e: var TtEngine) =
  e.stack.applyUnary(proc(a: int32): int32 = wneg(a))

proc opFloor(e: var TtEngine) =
  e.stack.applyUnary(proc(a: int32): int32 = ttFloor(a))

proc opCeiling(e: var TtEngine) =
  e.stack.applyUnary(proc(a: int32): int32 = ttCeil(a))

proc opMax(e: var TtEngine) =
  e.stack.applyBinary(proc(a, b: int32): int32 = max(a, b))

proc opMin(e: var TtEngine) =
  e.stack.applyBinary(proc(a, b: int32): int32 = min(a, b))

# ------------------------------------------------------------------
# Rounding (ports engine/round.rs).
# ------------------------------------------------------------------

proc opRound(e: var TtEngine) =
  let v = e.gfx.roundDist(e.stack.pop())
  e.stack.push(v)

# ------------------------------------------------------------------
# Delta exceptions (ports engine/delta.rs).
# ------------------------------------------------------------------

proc deltaBias(rawOp: int, base: int): int =
  (if rawOp == 0x71 or rawOp == 0x74: 16
   elif rawOp == 0x72 or rawOp == 0x75: 32
   else: 0) + base

proc opDeltap(e: var TtEngine, rawOp, insPc: int) =
  let ppem = int(e.gfx.retained.ppem)
  let pointCount = e.zoneLen(e.gfx.zp0)
  var n = e.stack.popCountChecked()
  n = min(n, e.stack.len div 2)
  let bias = deltaBias(rawOp, e.gfx.retained.deltaBase)
  let backCompat = e.gfx.backwardCompat
  let didIup = e.gfx.didIupX and e.gfx.didIupY
  for _ in 0 ..< n:
    let pix = e.stack.popUsize()
    var b = e.stack.pop()
    if pix < 0 or pix >= pointCount:
      continue
    let c = int((cast[uint32](b) and 0xF0u32) shr 4) + bias
    if ppem == c:
      b = (b and 0xFi32) - 8
      if b >= 0:
        b += 1
      b *= int32(1 shl (6 - e.gfx.retained.deltaShift))
      if backCompat:
        if not didIup and ((e.gfx.isComposite and
            e.gfx.freedom.y != 0) or
            e.zones[e.gfx.zp0].isTouched(pix, axY)):
          e.movePoint(e.gfx.zp0, pix, b)
      else:
        e.movePoint(e.gfx.zp0, pix, b)

proc opDeltac(e: var TtEngine, rawOp: int) =
  let ppem = int(e.gfx.retained.ppem)
  var n = e.stack.popCountChecked()
  n = min(n, e.stack.len div 2)
  let bias = deltaBias(rawOp, e.gfx.retained.deltaBase)
  for _ in 0 ..< n:
    let cix = e.stack.popUsize()
    var b = e.stack.pop()
    let c = int((cast[uint32](b) and 0xF0u32) shr 4) + bias
    if ppem == c:
      b = (b and 0xFi32) - 8
      if b >= 0:
        b += 1
      b *= int32(1 shl (6 - e.gfx.retained.deltaShift))
      let v = e.cvt.get(cix)
      e.cvt.set(cix, wadd(v, b))

# ------------------------------------------------------------------
# Miscellaneous (ports engine/misc.rs).
# ------------------------------------------------------------------

proc isGrayCleartype(t: Target): bool =
  not t.isMono and t.mode in {smNormal, smLight}

proc opGetinfo(e: var TtEngine) =
  let sel = e.stack.pop()
  # Full mode answers as FreeType's v35 grayscale interpreter does:
  # version 35 with the grayscale bit and no ClearType bits, so font
  # programs take their classic both-axes path.
  let full = e.gfx.retained.target.isFull()
  var res = 0i32
  if (sel and 1i32) != 0:
    res = if full: 35 else: 40
  if (sel and (1i32 shl 1)) != 0 and e.gfx.retained.isRotated:
    res = res or (1i32 shl 8)
  if (sel and (1i32 shl 2)) != 0 and e.gfx.retained.isStretched:
    res = res or (1i32 shl 9)
  if (sel and (1i32 shl 3)) != 0 and e.axisCount != 0:
    res = res or (1i32 shl 10)
  if full:
    if (sel and (1i32 shl 5)) != 0:
      res = res or (1i32 shl 12)
  elif e.gfx.retained.target.isSmooth():
    if (sel and (1i32 shl 6)) != 0:
      res = res or (1i32 shl 13)
    if (sel and (1i32 shl 8)) != 0 and
        e.gfx.retained.target.isVerticalLcd():
      res = res or (1i32 shl 15)
    if (sel and (1i32 shl 10)) != 0:
      res = res or (1i32 shl 17)
    if (sel and (1i32 shl 11)) != 0 and
        e.gfx.retained.target.symmetric():
      res = res or (1i32 shl 18)
    if (sel and (1i32 shl 12)) != 0 and
        isGrayCleartype(e.gfx.retained.target):
      res = res or (1i32 shl 19)
  e.stack.push(res)

proc opGetvariation(e: var TtEngine, insPc, op: int) =
  if e.axisCount != 0:
    for i in 0 ..< e.axisCount:
      e.stack.push(if i < e.coords.len: e.coords[i] else: 0)
  else:
    e.opUnknown(op, insPc)

proc opGetdata(e: var TtEngine, insPc, op: int) =
  if e.axisCount != 0:
    e.stack.push(17)
  else:
    e.opUnknown(op, insPc)

# ------------------------------------------------------------------
# Outlines part 1: flip/shift (ports engine/outline.rs).
# ------------------------------------------------------------------

proc opFlippt(e: var TtEngine) =
  let count = e.gfx.loopCounter
  e.gfx.loopCounter = 1
  if e.gfx.backwardCompat and e.gfx.didIupX and e.gfx.didIupY:
    for _ in 0 ..< count:
      discard e.stack.pop()
    return
  for _ in 0 ..< count:
    e.zones[zpGlyph].flipOnCurve(e.stack.popUsize())

proc setOnCurveRange(e: var TtEngine, on: bool) =
  let high = e.stack.popUsize()
  let low = e.stack.popUsize()
  # Exclusive end with overflow reported as a bad index (ports the
  # `checked_add(1)` in `set_on_curve_for_range`; unreachable on
  # 64-bit ints but kept for faithfulness).
  if high < 0:
    raise ttFail(teInvalidPointIndex)
  let hiExcl = high + 1
  if hiExcl <= high:
    raise ttFail(teInvalidPointIndex)
  if e.gfx.backwardCompat and e.gfx.didIupX and e.gfx.didIupY:
    return
  e.zones[zpGlyph].setOnCurve(low, hiExcl, on)

proc opFliprgon(e: var TtEngine) = e.setOnCurveRange(true)
proc opFliprgoff(e: var TtEngine) = e.setOnCurveRange(false)

proc opShp(e: var TtEngine, rawOp: int) =
  let disp = e.pointDisplacement(rawOp)
  let count = e.gfx.loopCounter
  e.gfx.loopCounter = 1
  for _ in 0 ..< count:
    e.moveZp2(e.stack.popUsize(), disp.dx, disp.dy, true)

proc opShc(e: var TtEngine, rawOp: int) =
  let cix = e.stack.popUsize()
  if not e.gfx.isPedantic and
      (cix < 0 or cix >= e.zones[e.gfx.zp2].contours.len):
    return
  let disp = e.pointDisplacement(rawOp)
  let zp = e.gfx.zp2
  let contours = e.zones[zp].contours
  if cix < 0 or cix >= contours.len:
    raise ttFail(teInvalidContourIndex)
  let start = if cix == 0: 0 else: contours[cix - 1] + 1
  let stop =
    if zp == zpTwilight: e.zones[zp].pts.len
    else: contours[cix] + 1
  for i in start ..< stop:
    if disp.zone != zp or disp.ix != i:
      e.moveZp2(i, disp.dx, disp.dy, true)

proc opShz(e: var TtEngine, rawOp, insPc: int) =
  let n = e.stack.pop()
  checkZp(int(n), insPc, rawOp, ord(e.prog.current))
  let disp = e.pointDisplacement(rawOp)
  let zp = e.gfx.zp2
  let stop =
    if zp == zpTwilight: e.zones[zp].pts.len
    elif e.zones[zp].contours.len > 0:
      e.zones[zp].contours[^1] + 1
    else: 0
  for i in 0 ..< stop:
    if disp.zone != zp or disp.ix != i:
      e.moveZp2(i, disp.dx, disp.dy, false)

proc opShpix(e: var TtEngine) =
  let inTwilight = e.gfx.zp0 == zpTwilight or
    e.gfx.zp1 == zpTwilight or e.gfx.zp2 == zpTwilight
  let amount = e.stack.pop()
  let dx = mul14(amount, e.gfx.freedom.x)
  let dy = mul14(amount, e.gfx.freedom.y)
  let count = e.gfx.loopCounter
  e.gfx.loopCounter = 1
  let didIup = e.gfx.didIupX and e.gfx.didIupY
  for _ in 0 ..< count:
    let p = e.stack.popUsize()
    if e.gfx.backwardCompat:
      if inTwilight or (not didIup and ((e.gfx.isComposite and
          e.gfx.freedom.y != 0) or
          e.zones[e.gfx.zp2].isTouched(p, axY))):
        e.moveZp2(p, dx, dy, true)
    else:
      e.moveZp2(p, dx, dy, true)

proc opMsirp(e: var TtEngine, rawOp: int) =
  let dist = e.stack.pop()
  let pix = e.stack.popUsize()
  if not e.gfx.isPedantic and not e.inBounds(
      [(e.gfx.zp1, pix), (e.gfx.zp0, e.gfx.rp0)]):
    return
  if e.gfx.zp1 == zpTwilight:
    e.zones[zpTwilight].checkPoint(pix)
    e.zones[e.gfx.zp0].checkPoint(e.gfx.rp0)
    let src = e.zones[e.gfx.zp0].pts[e.gfx.rp0]
    e.zones[zpTwilight].pts[pix].ox = src.ox
    e.zones[zpTwilight].pts[pix].oy = src.oy
    e.moveOriginal(e.gfx.zp1, pix, dist)
    let o = e.zones[zpTwilight].pts[pix]
    e.zones[zpTwilight].pts[pix].x = o.ox
    e.zones[zpTwilight].pts[pix].y = o.oy
  let d = e.gfx.project(e.projPt(e.gfx.zp1, pix),
    e.projPt(e.gfx.zp0, e.gfx.rp0))
  e.movePoint(e.gfx.zp1, pix, wsub(dist, d))
  e.gfx.rp1 = e.gfx.rp0
  e.gfx.rp2 = pix
  if (rawOp and 1) != 0:
    e.gfx.rp0 = pix

# ------------------------------------------------------------------
# Outlines part 2: MDAP/MIAP/MDRP/MIRP/ALIGNRP (move_point users).
# ------------------------------------------------------------------

proc opMdap(e: var TtEngine, rawOp: int) =
  let p = e.stack.popUsize()
  if not e.gfx.isPedantic and not e.inBounds([(e.gfx.zp0, p)]):
    e.gfx.rp0 = p
    e.gfx.rp1 = p
    return
  let dist =
    if (rawOp and 1) != 0 and not e.nativeCleartypeX():
      let cur = e.gfx.project(e.projPt(e.gfx.zp0, p), (0i32, 0i32))
      wsub(e.gfx.roundDist(cur), cur)
    else:
      0i32
  e.movePoint(e.gfx.zp0, p, dist)
  e.gfx.rp0 = p
  e.gfx.rp1 = p

proc opMiap(e: var TtEngine, rawOp: int) =
  let cix = e.stack.popUsize()
  let pix = e.stack.popUsize()
  var dist = e.cvt.get(cix)
  if e.gfx.zp0 == zpTwilight:
    let fv = e.gfx.freedom
    e.zones[zpTwilight].checkPoint(pix)
    e.zones[zpTwilight].pts[pix].ox = mul14(dist, fv.x)
    e.zones[zpTwilight].pts[pix].oy = mul14(dist, fv.y)
    e.zones[zpTwilight].pts[pix].x =
      e.zones[zpTwilight].pts[pix].ox
    e.zones[zpTwilight].pts[pix].y =
      e.zones[zpTwilight].pts[pix].oy
  let origDist = e.gfx.project(e.projPt(e.gfx.zp0, pix), (0i32, 0i32))
  if (rawOp and 1) != 0:
    let delta = wabs(wsub(dist, origDist))
    if delta > e.gfx.retained.cutin:
      dist = origDist
    dist = e.gfx.roundDist(dist)
  e.movePoint(e.gfx.zp0, pix, wsub(dist, origDist))
  e.gfx.rp0 = pix
  e.gfx.rp1 = pix

proc singleWidthAdjust(e: var TtEngine, origDist: int32): int32 =
  ## Single-width snap shared by MDRP/MIRP (wrapping, like FreeType).
  let cutin = e.gfx.retained.singleWidthCutin
  let value = e.gfx.retained.singleWidth
  if cutin > 0 and origDist < wadd(value, cutin) and
      origDist > wsub(value, cutin):
    if origDist >= 0: value else: wneg(value)
  else:
    origDist

proc minDistanceAdjust(e: var TtEngine, origDist,
    dist: int32): int32 =
  if origDist >= 0:
    max(dist, e.gfx.retained.minDistance)
  elif dist > wneg(e.gfx.retained.minDistance):
    wneg(e.gfx.retained.minDistance)
  else:
    dist

proc opMdrp(e: var TtEngine, rawOp: int) =
  let p = e.stack.popUsize()
  if not e.gfx.isPedantic and not e.inBounds(
      [(e.gfx.zp1, p), (e.gfx.zp0, e.gfx.rp0)]):
    e.gfx.rp1 = e.gfx.rp0
    e.gfx.rp2 = p
    if (rawOp and 16) != 0:
      e.gfx.rp0 = p
    return
  var origDist =
    if e.gfx.zp0 == zpTwilight or e.gfx.zp1 == zpTwilight:
      e.gfx.dualProject(e.origPt(e.gfx.zp1, p),
        e.origPt(e.gfx.zp0, e.gfx.rp0))
    else:
      fixedMul(e.gfx.dualProjectUnscaled(
        e.unscaledPt(e.gfx.zp1, p), e.unscaledPt(e.gfx.zp0, e.gfx.rp0)),
        e.gfx.unscaledToPixels())
  origDist = e.singleWidthAdjust(origDist)
  var dist =
    if (rawOp and 4) != 0: e.gfx.roundDist(origDist)
    else: origDist
  if (rawOp and 8) != 0:
    dist = e.minDistanceAdjust(origDist, dist)
  let curDist = e.gfx.project(e.projPt(e.gfx.zp1, p),
    e.projPt(e.gfx.zp0, e.gfx.rp0))
  e.movePoint(e.gfx.zp1, p, wsub(dist, curDist))
  e.gfx.rp1 = e.gfx.rp0
  e.gfx.rp2 = p
  if (rawOp and 16) != 0:
    e.gfx.rp0 = p

proc opMirp(e: var TtEngine, rawOp: int) =
  let n = int(wadd(e.stack.pop(), 1))
  let p = e.stack.popUsize()
  if not e.gfx.isPedantic and
      (not e.inBounds([(e.gfx.zp1, p), (e.gfx.zp0, e.gfx.rp0)]) or
      n < 0 or n > e.cvt.len):
    e.gfx.rp1 = e.gfx.rp0
    if (rawOp and 16) != 0:
      e.gfx.rp0 = p
    e.gfx.rp2 = p
    return
  var cvtDist =
    if n == 0: 0i32
    else: e.cvt.get(n - 1)
  cvtDist = e.singleWidthAdjust(cvtDist)
  if e.gfx.zp1 == zpTwilight:
    let fv = e.gfx.freedom
    e.zones[e.gfx.zp0].checkPoint(e.gfx.rp0)
    e.zones[zpTwilight].checkPoint(p)
    let base = e.zones[e.gfx.zp0].pts[e.gfx.rp0]
    e.zones[zpTwilight].pts[p].ox =
      wadd(base.ox, mul14(cvtDist, fv.x))
    e.zones[zpTwilight].pts[p].oy =
      wadd(base.oy, mul14(cvtDist, fv.y))
    e.zones[zpTwilight].pts[p].x =
      e.zones[zpTwilight].pts[p].ox
    e.zones[zpTwilight].pts[p].y =
      e.zones[zpTwilight].pts[p].oy
  let origDist = e.gfx.dualProject(e.origPt(e.gfx.zp1, p),
    e.origPt(e.gfx.zp0, e.gfx.rp0))
  let curDist = e.gfx.project(e.projPt(e.gfx.zp1, p),
    e.projPt(e.gfx.zp0, e.gfx.rp0))
  if e.gfx.retained.autoFlip and (origDist xor cvtDist) < 0:
    cvtDist = wneg(cvtDist)
  var dist = cvtDist
  if (rawOp and 4) != 0:
    if e.gfx.zp0 == e.gfx.zp1:
      let delta = wabs(wsub(cvtDist, origDist))
      if delta > e.gfx.retained.cutin:
        dist = origDist
      else:
        dist = cvtDist
    dist = e.gfx.roundDist(dist)
  if (rawOp and 8) != 0:
    dist = e.minDistanceAdjust(origDist, dist)
  e.movePoint(e.gfx.zp1, p, wsub(dist, curDist))
  e.gfx.rp1 = e.gfx.rp0
  if (rawOp and 16) != 0:
    e.gfx.rp0 = p
  e.gfx.rp2 = p

proc opAlignrp(e: var TtEngine) =
  let count = e.gfx.loopCounter
  e.gfx.loopCounter = 1
  for _ in 0 ..< count:
    let p = e.stack.popUsize()
    let d = e.gfx.project(e.projPt(e.gfx.zp1, p),
      e.projPt(e.gfx.zp0, e.gfx.rp0))
    e.movePoint(e.gfx.zp1, p, wneg(d))

# ------------------------------------------------------------------
# Outlines part 3: ISECT/ALIGNPTS/IP/IUP/UTP + dispatch + run.
# ------------------------------------------------------------------

proc opIsect(e: var TtEngine) =
  let b1 = e.stack.popUsize()
  let b0 = e.stack.popUsize()
  let a1 = e.stack.popUsize()
  let a0 = e.stack.popUsize()
  let pix = e.stack.popUsize()
  let pa0 = e.projPt(e.gfx.zp1, a0)
  let pa1 = e.projPt(e.gfx.zp1, a1)
  let pb0 = e.projPt(e.gfx.zp0, b0)
  let pb1 = e.projPt(e.gfx.zp0, b1)
  let dbx = wsub(pb1.x, pb0.x)
  let dby = wsub(pb1.y, pb0.y)
  let dax = wsub(pa1.x, pa0.x)
  let day = wsub(pa1.y, pa0.y)
  let dx = wsub(pb0.x, pa0.x)
  let dy = wsub(pb0.y, pa0.y)
  let disc = wadd(mulDiv(dax, wneg(dby), 0x40),
    mulDiv(day, dbx, 0x40))
  let dot = wadd(mulDiv(dax, dbx, 0x40), mulDiv(day, dby, 0x40))
  e.zones[e.gfx.zp2].checkPoint(pix)
  if wmul(wabs(disc), 19) > wabs(dot):
    let v = wadd(mulDiv(dx, wneg(dby), 0x40), mulDiv(dy, dbx, 0x40))
    let x = mulDiv(v, dax, disc)
    let y = mulDiv(v, day, disc)
    e.zones[e.gfx.zp2].pts[pix].x = wadd(pa0.x, x)
    e.zones[e.gfx.zp2].pts[pix].y = wadd(pa0.y, y)
  else:
    e.zones[e.gfx.zp2].pts[pix].x =
      wadd(wadd(pa0.x, pa1.x), wadd(pb0.x, pb1.x)) div 4
    e.zones[e.gfx.zp2].pts[pix].y =
      wadd(wadd(pa0.y, pa1.y), wadd(pb0.y, pb1.y)) div 4
  e.zones[e.gfx.zp2].touch(pix, axBoth)

proc opAlignpts(e: var TtEngine) =
  let p2 = e.stack.popUsize()
  let p1 = e.stack.popUsize()
  let d = e.gfx.project(e.projPt(e.gfx.zp0, p2),
    e.projPt(e.gfx.zp1, p1)) div 2
  e.movePoint(e.gfx.zp1, p1, d)
  e.movePoint(e.gfx.zp0, p2, wneg(d))

proc opIp(e: var TtEngine) =
  let count = e.gfx.loopCounter
  e.gfx.loopCounter = 1
  if not e.gfx.isPedantic and not e.inBounds(
      [(e.gfx.zp0, e.gfx.rp1), (e.gfx.zp1, e.gfx.rp2)]):
    return
  let inTwilight = e.gfx.zp0 == zpTwilight or
    e.gfx.zp1 == zpTwilight or e.gfx.zp2 == zpTwilight
  let orusBase =
    if inTwilight: e.origPt(e.gfx.zp0, e.gfx.rp1)
    else: e.unscaledPt(e.gfx.zp0, e.gfx.rp1)
  let curBase = e.projPt(e.gfx.zp0, e.gfx.rp1)
  let oldRange =
    if inTwilight:
      e.gfx.dualProject(e.origPt(e.gfx.zp1, e.gfx.rp2), orusBase)
    else:
      e.gfx.dualProjectUnscaled(e.unscaledPt(e.gfx.zp1, e.gfx.rp2),
        orusBase)
  let curRange = e.gfx.project(e.projPt(e.gfx.zp1, e.gfx.rp2), curBase)
  for _ in 0 ..< count:
    let pt = e.stack.popUsize()
    if not e.gfx.isPedantic and not e.inBounds([(e.gfx.zp2, pt)]):
      continue
    let origDist =
      if inTwilight:
        e.gfx.dualProject(e.origPt(e.gfx.zp2, pt), orusBase)
      else:
        e.gfx.dualProjectUnscaled(e.unscaledPt(e.gfx.zp2, pt), orusBase)
    let curDist = e.gfx.project(e.projPt(e.gfx.zp2, pt), curBase)
    let newDist =
      if origDist != 0:
        if oldRange != 0: mulDiv(origDist, curRange, oldRange)
        else: origDist
      else:
        0i32
    e.movePoint(e.gfx.zp2, pt, wsub(newDist, curDist))

proc opIup(e: var TtEngine, rawOp: int) =
  let axis = if (rawOp and 1) != 0: axX else: axY
  var run = true
  if e.gfx.backwardCompat:
    if e.gfx.didIupX and e.gfx.didIupY:
      run = false
    if axis == axX:
      e.gfx.didIupX = true
    else:
      e.gfx.didIupY = true
  if run:
    for ci in 0 ..< e.zones[zpGlyph].contours.len:
      e.zones[zpGlyph].iupContour(ci, axis)

proc opUtp(e: var TtEngine) =
  let p = e.stack.popUsize()
  let ax =
    if e.gfx.freedom.x != 0 and e.gfx.freedom.y != 0: 2
    elif e.gfx.freedom.x != 0: 0
    elif e.gfx.freedom.y != 0: 1
    else: -1
  if ax == 2:
    e.zones[e.gfx.zp0].untouch(p, axBoth)
  elif ax == 0:
    e.zones[e.gfx.zp0].untouch(p, axX)
  elif ax == 1:
    e.zones[e.gfx.zp0].untouch(p, axY)

# ------------------------------------------------------------------
# Dispatch + run loop (ports engine/dispatch.rs).
# ------------------------------------------------------------------

proc dispatchInner(e: var TtEngine, op, insPc: int, ops: seq[int32]) =
  case op
  of 0x00..0x05: e.opSvtca(op)
  of 0x06..0x09: e.opSvtl(op)
  of 0x0A: e.opSpvfs()
  of 0x0B: e.opSfvfs()
  of 0x0C: e.opGpv()
  of 0x0D: e.opGfv()
  of 0x0E: e.opSfvtpv()
  of 0x0F: e.opIsect()
  of 0x10: e.opSrp0()
  of 0x11: e.opSrp1()
  of 0x12: e.opSrp2()
  of 0x13: e.opSzp0(insPc, op)
  of 0x14: e.opSzp1(insPc, op)
  of 0x15: e.opSzp2(insPc, op)
  of 0x16: e.opSzps(insPc, op)
  of 0x17: e.opSloop(insPc, op)
  of 0x18: e.opRtg()
  of 0x19: e.opRthg()
  of 0x1A: e.opSmd()
  of 0x1B: e.opElse()
  of 0x1C: e.opJmpr(insPc, op)
  of 0x1D: e.opScvtci()
  of 0x1E: e.opSswci()
  of 0x1F: e.opSsw()
  of 0x20: e.opDup()
  of 0x21: e.opPop()
  of 0x22: e.opClear()
  of 0x23: e.opSwap()
  of 0x24: e.opDepth()
  of 0x25: e.opCindex()
  of 0x26: e.opMindex()
  of 0x27: e.opAlignpts()
  of 0x29: e.opUtp()
  of 0x2A: e.opLoopcall(insPc, op)
  of 0x2B: e.opCall(insPc, op)
  of 0x2C: e.opFdef(insPc, op)
  of 0x2D: e.opEndf()
  of 0x2E..0x2F: e.opMdap(op)
  of 0x30..0x31: e.opIup(op)
  of 0x32..0x33: e.opShp(op)
  of 0x34..0x35: e.opShc(op)
  of 0x36..0x37: e.opShz(op, insPc)
  of 0x38: e.opShpix()
  of 0x39: e.opIp()
  of 0x3A..0x3B: e.opMsirp(op)
  of 0x3C: e.opAlignrp()
  of 0x3D: e.opRtdg()
  of 0x3E..0x3F: e.opMiap(op)
  of 0x40..0x41: e.opPush(ops)
  of 0x42: e.opWs()
  of 0x43: e.opRs()
  of 0x44: e.opWcvtp()
  of 0x45: e.opRcvt()
  of 0x46..0x47: e.opGc(op)
  of 0x48: e.opScfs()
  of 0x49..0x4A: e.opMd(op)
  of 0x4B: e.opMppem()
  of 0x4C: e.opMps()
  of 0x4D: e.opFlipon()
  of 0x4E: e.opFlipoff()
  of 0x4F: e.opPop()
  of 0x50: e.opLt()
  of 0x51: e.opLteq()
  of 0x52: e.opGt()
  of 0x53: e.opGteq()
  of 0x54: e.opEq()
  of 0x55: e.opNeq()
  of 0x56: e.opOdd()
  of 0x57: e.opEven()
  of 0x58: e.opIf()
  of 0x59: e.opEif()
  of 0x5A: e.opAnd()
  of 0x5B: e.opOr()
  of 0x5C: e.opNot()
  of 0x5D: e.opDeltap(op, insPc)
  of 0x5E: e.opSdb()
  of 0x5F: e.opSds(insPc, op)
  of 0x60: e.opAdd()
  of 0x61: e.opSub()
  of 0x62: e.opDiv()
  of 0x63: e.opMul()
  of 0x64: e.opAbs()
  of 0x65: e.opNeg()
  of 0x66: e.opFloor()
  of 0x67: e.opCeiling()
  of 0x68..0x6B: e.opRound()
  of 0x6C..0x6F: discard
  of 0x70: e.opWcvtf()
  of 0x71..0x72: e.opDeltap(op, insPc)
  of 0x73..0x75: e.opDeltac(op)
  of 0x76: e.opSround()
  of 0x77: e.opS45round()
  of 0x78: e.opJrot(insPc, op)
  of 0x79: e.opJrof(insPc, op)
  of 0x7A: e.opRoff()
  of 0x7C: e.opRutg()
  of 0x7D: e.opRdtg()
  of 0x7E: e.opSangw()
  of 0x7F: discard
  of 0x80: e.opFlippt()
  of 0x81: e.opFliprgon()
  of 0x82: e.opFliprgoff()
  of 0x85: e.opScanctrl()
  of 0x86..0x87: e.opSdpvtl(op)
  of 0x88: e.opGetinfo()
  of 0x89: e.opIdef(insPc, op)
  of 0x8A: e.opRoll()
  of 0x8B: e.opMax()
  of 0x8C: e.opMin()
  of 0x8D: e.opScantype()
  of 0x8E: e.opInstctrl()
  of 0x91: e.opGetvariation(insPc, op)
  of 0x92: e.opGetdata(insPc, op)
  else:
    if op >= 0xE0:
      e.opMirp(op)
    elif op >= 0xC0:
      e.opMdrp(op)
    elif op >= 0xB0:
      e.opPush(ops)
    else:
      e.opUnknown(op, insPc)

proc dispatch(e: var TtEngine, op, insPc: int, ops: seq[int32]) =
  let curProg = ord(e.prog.current)
  try:
    e.dispatchInner(op, insPc, ops)
  except TtError as err:
    if err.pc < 0:
      err.pc = insPc
      err.opcode = op
      err.program = curProg
    raise

proc run*(e: var TtEngine) =
  ## Decodes and dispatches until the program ends. Faults carry
  ## program/pc/opcode context (mirrors skrifa `Engine::run`).
  var count = 0
  while e.prog.cursor.pc >= 0 and
      e.prog.cursor.pc < e.prog.cursor.code.len:
    let insPc = e.prog.cursor.pc
    let (op, nextPc, ops) = decodeAt(e.prog.cursor.code, insPc, insPc,
      ord(e.prog.current))
    e.prog.cursor.pc = nextPc
    e.dispatch(op, insPc, ops)
    inc count
    if count > maxRunInstructions:
      raise failAt(teExceededExecutionBudget, insPc, op,
        ord(e.prog.current))

proc runProgram*(e: var TtEngine, prog: TtProgram, pedantic: bool) =
  ## Resets state for `prog` and executes it (mirrors `run_program`).
  e.reset(prog, pedantic)
  e.run()
