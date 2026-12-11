## Autohint target/scale types, ported from skrifa
## `outline/autohint/metrics/mod.rs` (`HintScale`, `HintScaleFlags`) and
## `outline/hint.rs` (`Target`, `SmoothMode`).
##
## Fixed-point helpers match `font-types/src/fixed.rs` exactly
## (rounding included) so grid positions agree with FreeType/skrifa.

type
  SmoothMode* = enum
    smNormal
    smLight
    smLcd
    smVerticalLcd
    smFull ## Fit both axes for grayscale rendering.

  HintTarget* = enum
    htMono
    htSmooth

  Target* = object
    case isMono*: bool
    of true:
      discard
    of false:
      mode*: SmoothMode
      symmetricRendering*: bool
      preserveLinearMetrics*: bool

proc monoTarget*(): Target =
  Target(isMono: true)

proc smoothTarget*(mode = smNormal, symmetric = true,
    preserve = false): Target =
  Target(isMono: false, mode: mode, symmetricRendering: symmetric,
    preserveLinearMetrics: preserve)

proc isSmooth*(t: Target): bool = not t.isMono
proc isMonoT*(t: Target): bool = t.isMono
proc isLight*(t: Target): bool =
  not t.isMono and (t.mode == smLight or t.preserveLinearMetrics)
proc isFull*(t: Target): bool =
  not t.isMono and t.mode == smFull and not t.preserveLinearMetrics
proc isLcd*(t: Target): bool =
  not t.isMono and t.mode == smLcd
proc isVerticalLcd*(t: Target): bool =
  not t.isMono and t.mode == smVerticalLcd
proc preserveLinear*(t: Target): bool =
  not t.isMono and t.preserveLinearMetrics
proc symmetric*(t: Target): bool =
  not t.isMono and t.symmetricRendering

const
  sfHorizontalSnap* = 1u32 shl 0
  sfVerticalSnap* = 1u32 shl 1
  sfStemAdjust* = 1u32 shl 2
  sfMono* = 1u32 shl 3
  sfNoHorizontal* = 1u32 shl 4
  sfNoVertical* = 1u32 shl 5
  sfNoAdvance* = 1u32 shl 6

type
  HintScaleFlags* = uint32
  HintScale* = object
    flags*: HintScaleFlags
    xScale*: int32
    yScale*: int32
    xDelta*: int32
    yDelta*: int32
    size*: float32
    unitsPerEm*: int32

proc hasFlag*(s: HintScale, f: uint32): bool = (s.flags and f) != 0

proc fixedMul*(a, b: int32): int32 =
  let ab = int64(a) * int64(b)
  let adj = 0x8000i64 - (if ab < 0: 1i64 else: 0i64)
  int32((ab + adj) shr 16)

proc fixedDiv*(a, b: int32): int32 =
  if b == 0:
    return 0x7FFFFFFFi32
  let sign = (a < 0) xor (b < 0)
  let au = uint64(if a < 0: -int64(a) else: int64(a))
  let bu = uint64(if b < 0: -int64(b) else: int64(b))
  let q = uint32(((au shl 16) + (bu shr 1)) div bu)
  if sign: -cast[int32](q) else: cast[int32](q)

proc fixedMulDiv*(a, b, c: int32): int32 =
  if c == 0:
    return 0x7FFFFFFFi32
  let sign = ((a < 0) xor (b < 0) xor (c < 0))
  let au = uint64(if a < 0: -int64(a) else: int64(a))
  let bu = uint64(if b < 0: -int64(b) else: int64(b))
  let cu = uint64(if c < 0: -int64(c) else: int64(c))
  let q = uint32((au * bu) div cu)
  if sign: -cast[int32](q) else: cast[int32](q)

proc pixRound*(a: int32): int32 =
  int32((int64(a) + 32) and (not 63i64))

proc pixFloor*(a: int32): int32 =
  a and (not 63i32)

proc derivedConstant*(upem, v: int32): int32 =
  v * upem div 2048

proc newScale*(size: float32, upem: int32, isItalic: bool,
    t: Target): HintScale =
  ## Ports skrifa `HintScale::new` for the Default (Latin) script group.
  ## CJK `NO_ADVANCE` handling lives in the caller (latin-only here).
  let sc = int32(float64(size) * 4194304.0 / float64(upem) + 0.5)
  var flags: uint32 = 0
  let isMono = t.isMono
  let isLight = t.isLight()
  let isFull = t.isFull()
  if isMono or isFull or t.isLcd():
    flags = flags or sfHorizontalSnap
  if isMono or isFull or t.isVerticalLcd():
    flags = flags or sfVerticalSnap
  if not (t.isLcd() or isLight):
    flags = flags or sfStemAdjust
  if isMono:
    flags = flags or sfMono
  if t.isLcd() or isLight or (isItalic and not isFull):
    flags = flags or sfNoHorizontal
  HintScale(flags: flags, xScale: sc, yScale: sc,
    xDelta: 0, yDelta: 0, size: size, unitsPerEm: upem)
