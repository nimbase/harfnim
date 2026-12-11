## TrueType graphics state (Phase A2).
##
## Ports skrifa `outline/glyf/hint/graphics.rs` plus the vector parts
## of `projection.rs` (cached axis kinds, fdotp, project/dual_project).
## The move vector deliberately follows FreeType 2.15 `Compute_Funcs`
## rather than skrifa, so hinted outlines match FreeType.
## Point movement (move_point etc.) arrives with the A3 engine; the
## state it reads and writes lives here.
##
## Units: vectors are 2.14 in plain int32; round/cutin/min-distance
## values are 26.6.

import ./fixed
import ./round
import ./errors
import ../autohint/types

type
  TtAxis* = enum
    axBoth
    axX
    axY

  TtVec* = tuple[x, y: int32]
    ## 2.14 unit vector.

  TtRetained* = object
    autoFlip*: bool
    cutin*: int32
      ## Control value cut-in, 26.6.
    deltaBase*: int
    deltaShift*: int
    instructControl*: int
    minDistance*: int32
      ## 26.6.
    scanControl*: bool
    scanType*: int32
    singleWidthCutin*: int32
    singleWidth*: int32
    target*: Target
    scale*: int32
      ## Font units to 26.6 (16.16).
    ppem*: int32
    isRotated*: bool
    isStretched*: bool

  TtGraphics* = object
    retained*: TtRetained
    proj*: TtVec
    projAxis*: TtAxis
    dualProj*: TtVec
    dualProjAxis*: TtAxis
    freedom*: TtVec
    freedomAxis*: TtAxis
    fdotp*: int32
      ## 2.14 dot product of freedom and projection vectors, rounded
      ## like FreeType's `Compute_Funcs` (`F_dot_P`).
    moveVec*: TtVec
      ## 16.16 per-axis step along the freedom vector for one unit of
      ## projected distance (FreeType's `moveVector`); zero when the
      ## vectors are too close to orthogonal for a valid move.
    roundState*: TtRoundState
    rp0*, rp1*, rp2*: int
    loopCounter*: int
    zp0*, zp1*, zp2*: int
      ## Zone pointers: 0 = twilight, 1 = glyph.
    isComposite*: bool
    backwardCompat*: bool
    isPedantic*: bool
    didIupX*: bool
    didIupY*: bool

proc defaultRetained*(scale, ppem: int32, t: Target): TtRetained =
  TtRetained(autoFlip: true, cutin: 68, deltaBase: 9, deltaShift: 3,
    instructControl: 0, minDistance: 64, scanControl: false,
    scanType: 0, singleWidthCutin: 0, singleWidth: 0, target: t,
    scale: scale, ppem: ppem, isRotated: false, isStretched: false)

proc updateProjectionState*(g: var TtGraphics) =
  ## Refreshes cached axis kinds, fdotp and the move vector after
  ## vector changes. Follows FreeType 2.15 `Compute_Funcs`: projections
  ## with |F_dot_P| < 0x1555 do not move points at all, near-collinear
  ## ones (F_dot_P >= 0x3FFE) move by the freedom vector itself, and
  ## the rest scale it by 1 / F_dot_P in 16.16.
  const one = 0x4000i32
  let fx = g.freedom.x
  let fy = g.freedom.y
  # Vectors come from normalize14 or axis constants, so this stays
  # near +-0x4000; the sum still wraps rather than faults, like the
  # rest of the engine, should that ever not hold.
  let dot = cast[int64](cast[uint64](int64(g.proj.x) * int64(fx)) +
    cast[uint64](int64(g.proj.y) * int64(fy)) + 0x2000'u64) shr 14
  g.fdotp = cast[int32](uint32(cast[uint64](dot) and 0xFFFF_FFFF'u64))
  if dot >= 0x3FFE:
    g.moveVec = (wmul(fx, 4), wmul(fy, 4))
  elif dot > -0x1555 and dot < 0x1555:
    g.moveVec = (0i32, 0i32)
  else:
    let mx = int64(fx) * 0x10000 div dot
    let my = int64(fy) * 0x10000 div dot
    g.moveVec = (cast[int32](uint32(cast[uint64](mx) and 0xFFFF_FFFF'u64)),
      cast[int32](uint32(cast[uint64](my) and 0xFFFF_FFFF'u64)))
  g.projAxis = axBoth
  if g.proj.x == one: g.projAxis = axX
  elif g.proj.y == one: g.projAxis = axY
  g.dualProjAxis = axBoth
  if g.dualProj.x == one: g.dualProjAxis = axX
  elif g.dualProj.y == one: g.dualProjAxis = axY
  g.freedomAxis = axBoth
  if dot >= 0x3FFE:
    if fx == one: g.freedomAxis = axX
    elif fy == one: g.freedomAxis = axY

proc defaultGraphics*(scale, ppem: int32, t: Target): TtGraphics =
  result.retained = defaultRetained(scale, ppem, t)
  result.proj = (0x4000i32, 0i32)
  result.projAxis = axBoth
  result.dualProj = (0x4000i32, 0i32)
  result.dualProjAxis = axBoth
  result.freedom = (0x4000i32, 0i32)
  result.freedomAxis = axBoth
  result.fdotp = 0x4000
  result.moveVec = (0x10000i32, 0i32)
  result.roundState = defaultRoundState()
  result.loopCounter = 1
  result.backwardCompat = true
  result.updateProjectionState()

proc unscaledToPixels*(g: TtGraphics): int32 =
  ## Font units to 26.6 (16.16 instance scale). Unlike FreeType/skrifa
  ## — whose loaders pre-scale composite points, hence the identity
  ## branch there — harfnim outlines stay uniformly font-unit
  ## (composites come pre-expanded, not pre-scaled), so the scale
  ## always applies. The DELTAP/SHPIX `isComposite` move gating in the
  ## engine is unaffected (it never depended on this scale).
  g.retained.scale

proc reset*(g: var TtGraphics) =
  ## Clears per-glyph state, keeping retained settings, zone pointers
  ## and the composite flag (zones themselves are reloaded by A3).
  let retained = g.retained
  let zp0 = g.zp0
  let zp1 = g.zp1
  let zp2 = g.zp2
  let isComposite = g.isComposite
  let sc = retained.scale
  let ppem = retained.ppem
  let t = retained.target
  g = defaultGraphics(sc, ppem, t)
  g.retained = retained
  g.zp0 = zp0
  g.zp1 = zp1
  g.zp2 = zp2
  g.isComposite = isComposite
  # Refresh cached axes/fdotp from the default vectors (mirrors
  # skrifa `GraphicsState::reset`, which calls
  # `update_projection_state`). Without this the axes stay Both and
  # point movement wrongly takes the both-axis path (with its
  # horizontal-projection exception) instead of suppressing moves in
  # backward-compatibility mode.
  g.updateProjectionState()

proc resetRetained*(g: var TtGraphics) =
  ## Restores retained defaults, keeping scale/ppem/target.
  g.retained = defaultRetained(g.retained.scale, g.retained.ppem,
    g.retained.target)

proc project*(g: TtGraphics, v1, v2: tuple[x, y: int32]): int32 =
  ## Projection of (v1 - v2) along the projection vector (26.6 in/out).
  case g.projAxis
  of axX: v1.x - v2.x
  of axY: v1.y - v2.y
  of axBoth:
    dot14(v1.x - v2.x, v1.y - v2.y, g.proj.x, g.proj.y)

proc dualProject*(g: TtGraphics, v1, v2: tuple[x, y: int32]): int32 =
  case g.dualProjAxis
  of axX: v1.x - v2.x
  of axY: v1.y - v2.y
  of axBoth:
    dot14(v1.x - v2.x, v1.y - v2.y, g.dualProj.x, g.dualProj.y)

proc dualProjectUnscaled*(g: TtGraphics, v1, v2: tuple[x, y: int32]): int32 =
  ## Same, for unscaled font-unit points (plain int32 in/out).
  case g.dualProjAxis
  of axX: v1.x - v2.x
  of axY: v1.y - v2.y
  of axBoth:
    dot14(v1.x - v2.x, v1.y - v2.y, g.dualProj.x, g.dualProj.y)

proc roundDist*(g: TtGraphics, d: int32): int32 =
  roundDist(g.roundState, d)
