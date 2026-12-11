## Fixed-point helpers for the TrueType interpreter (Phase A2).
##
## Ports skrifa `outline/glyf/hint/math.rs` exactly, including
## wrapping arithmetic and FreeType rounding quirks. Conventions:
## - 26.6 pixel values are plain `int32` (matches the autohint modules).
## - 16.16 `Fixed` values are plain `int32`.
## - 2.14 vector components (`mul14`, `normalize14`, `dot14`) are
##   plain `int32` holding 2.14 bits.
## All wrapping goes through explicit uint32 casts so debug builds
## never fault on overflow (the interpreter relies on wraparound).

import std/bitops

proc wadd*(a, b: int32): int32 =
  cast[int32](cast[uint32](a) + cast[uint32](b))

proc wsub*(a, b: int32): int32 =
  cast[int32](cast[uint32](a) - cast[uint32](b))

proc wneg*(a: int32): int32 =
  cast[int32](0u32 - cast[uint32](a))

proc wmul*(a, b: int32): int32 =
  cast[int32](cast[uint32](a) * cast[uint32](b))

proc wdiv*(a, b: int32): int32 =
  ## Wrapping division: MIN div -1 wraps to MIN instead of faulting.
  if a == low(int32) and b == -1:
    low(int32)
  else:
    a div b

proc ttFloor*(x: int32): int32 =
  x and (not 63i32)

proc ttRound*(x: int32): int32 =
  ttFloor(wadd(x, 32))

proc ttCeil*(x: int32): int32 =
  ttFloor(wadd(x, 63))

proc roundPad*(x, n: int32): int32 =
  wadd(x, n div 2) and (not (n - 1))

# NOTE: 16.16 fixedMul/fixedDiv live canonically in autohint/types
# (byte-identical semantics); this module keeps only what skrifa
# math.rs adds (rounding mulDiv, mulDivNoRound, mul14, dot14,
# normalize14, wrapping ttFloor/ttCeil/roundPad).

proc mulFix*(a, b: int32): int32 =
  ## a * b in 16.16 rounded half away from zero (FT_MulFix), wrapped
  ## to 32 bits instead of range-checked like the rest of the engine.
  let ab = int64(a) * int64(b)
  let adj = 0x8000i64 - (if ab < 0: 1i64 else: 0i64)
  cast[int32](uint32(cast[uint64]((ab + adj) shr 16) and 0xFFFF_FFFF'u64))

proc mulDiv*(a, b, c: int32): int32 =
  ## a * b / c in 16.16 with FreeType rounding.
  if c == 0:
    return 0x7FFFFFFFi32
  let sign = (a < 0) xor (b < 0) xor (c < 0)
  let au = uint64(if a < 0: -int64(a) else: int64(a))
  let bu = uint64(if b < 0: -int64(b) else: int64(b))
  let cu = uint64(if c < 0: -int64(c) else: int64(c))
  let q = uint32((au * bu + cu div 2) div cu)
  if sign: -cast[int32](q) else: cast[int32](q)

proc mulDivNoRound*(a, b, c: int32): int32 =
  ## a * b / c truncated toward zero (FT_MulDiv_NoRound). Division by
  ## zero saturates; i32::MIN operands wrap instead of faulting.
  var sign = 1i32
  # NB: i32 -> int64 sign-extends, then reinterpret as u64, matching
  # Rust `as u64` (the double uint32 cast would zero-extend instead).
  var au = cast[uint64](int64(a))
  var bu = cast[uint64](int64(b))
  var cu = cast[uint64](int64(c))
  if a < 0:
    au = 0u64 - au
    sign = -sign
  if b < 0:
    bu = 0u64 - bu
    sign = -sign
  if c < 0:
    cu = 0u64 - cu
    sign = -sign
  let mag =
    if cu > 0: cast[int32](cast[uint32](au * bu div cu))
    else: 0x7FFFFFFFi32
  if sign < 0: wneg(mag) else: mag

proc mul14*(a, b: int32): int32 =
  ## 2.14 multiply (TT_MulFix14).
  var v = int64(a) * int64(b)
  v += 0x2000 + (v shr 63)
  int32(v shr 14)

proc dot14*(ax, ay, bx, by: int32): int32 =
  ## 2.14 dot product.
  var v = int64(ax) * int64(bx) + int64(ay) * int64(by)
  v += 0x2000 + (v shr 63)
  int32(v shr 14)

proc normalize14*(x, y: int32): tuple[x, y: int32] =
  ## Normalizes a 2.14 vector (FT_Vector_NormLen port).
  var sx = 1i32
  var sy = 1i32
  var ux = cast[uint32](x)
  var uy = cast[uint32](y)
  if x < 0:
    ux = 0u32 - ux
    sx = -sx
  if y < 0:
    uy = 0u32 - uy
    sy = -sy
  if ux == 0:
    result.x = x div 4
    result.y = 0
    if uy > 0:
      result.y = wdiv(wmul(sy, 0x10000), 4)
    return
  if uy == 0:
    result.y = y div 4
    result.x = 0
    if ux > 0:
      result.x = wdiv(wmul(sx, 0x10000), 4)
    return
  var len: uint32
  if ux > uy: len = ux + (uy shr 1)
  else: len = uy + (ux shr 1)
  var shift = int32(countLeadingZeroBits(len))
  if len >= (0xAAAAAAAAu32 shr shift):
    shift = shift - 15 - 1
  else:
    shift = shift - 15
  if shift > 0:
    let s = shift
    ux = ux shl s
    uy = uy shl s
    if ux > uy: len = ux + (uy shr 1)
    else: len = uy + (ux shr 1)
  else:
    let s = -shift
    ux = ux shr s
    uy = uy shr s
    len = len shr s
  var b = wsub(0x10000i32, cast[int32](len))
  let px = cast[int32](ux)
  let py = cast[int32](uy)
  while true:
    let u = cast[uint32](wadd(px, wmul(px, b) shr 16))
    let v = cast[uint32](wadd(py, wmul(py, b) shr 16))
    var z = wdiv(wneg(cast[int32](u * u + v * v)), 0x200i32)
    z = wdiv(wmul(z, wadd(0x10000i32, b) shr 8), 0x10000i32)
    b = wadd(b, z)
    if z <= 0:
      result.x = wdiv(wmul(cast[int32](u), sx), 4)
      result.y = wdiv(wmul(cast[int32](v), sy), 4)
      break
