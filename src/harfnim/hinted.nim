## Hinted glyph outlines at a device pixel size.
##
## `drawHintedGlyph` picks a hinter the way skrifa's `AutoFallback`
## engine does: the TrueType interpreter when the font ships bytecode,
## otherwise the automatic hinter. A font that turns hinting off for
## the size (`gasp`, `INSTCTRL`), or a glyph the hinter cannot handle,
## is drawn unhinted at the same scale, so callers always get points in
## one unit: 26.6 fixed-point device pixels, y up, glyph origin at 0,0.
##
## The default `smLight` target fits the vertical axis and suits
## fractional horizontal pen positions. Use `smoothTarget(smFull)`
## to fit both axes for grayscale rendering. Both leave shaping
## advances unhinted.

import ./draw
import ./buffer
import ./font
import ./autohint/types
import ./autohint/instance
import ./tt/session

proc clearThreadHintCaches*() =
  ## Releases the calling thread's interpreter, autohint and decoded outline
  ## caches. Call this before a rendering worker exits.
  clearThreadTtCaches()
  clearThreadAutohintCache()
  clearThreadOutlineCaches()

type
  HintEngine* = enum
    ## Which hinter `drawHintedGlyph` may use.
    heAuto ## Bytecode when the font has it, else the automatic hinter.
    heInterpreter ## Bytecode only; fonts without bytecode are drawn unhinted.
    heAutohint ## The automatic hinter, even for fonts with bytecode.
    heNone ## No hinting: the outline scaled to 26.6 device pixels.

  HintOutcome* = enum
    ## How `drawHintedGlyph` produced the outline.
    hoMissing ## Nothing was drawn: bad pixel size or no usable glyph outline.
    hoUnhinted ## Scaled without hinting.
    hoInterpreter ## Hinted by the TrueType bytecode interpreter.
    hoAutohint ## Hinted by the automatic hinter.

const maxHintPpem* = 2048.0
  ## Largest pixel size `drawHintedGlyph` accepts; hinting has no
  ## visible effect long before this and larger sizes risk overflowing
  ## 26.6 coordinates.

proc drawn*(o: HintOutcome): bool {.inline.} =
  ## True when the outline was emitted, hinted or not.
  o != hoMissing

proc midpoint(a, b: tuple[x, y: int32, onCurve: bool]): DrawPoint =
  (int32((int64(a.x) + int64(b.x)) div 2), int32((int64(a.y) + int64(b.y)) div 2))

proc emitTrueTypeContour*(
    pts: openArray[tuple[x, y: int32, onCurve: bool]], cb: proc(op: DrawOp) {.closure.}
) =
  ## Emits one closed TrueType contour: quadratic segments with implied
  ## on-curve midpoints between consecutive off-curve points, and a
  ## start that may itself be off-curve (FreeType `FT_Outline_Decompose`
  ## order).
  let n = pts.len
  if n == 0:
    return
  var
    start: DrawPoint
    first = 0
    last = n - 1
  if pts[0].onCurve:
    start = (pts[0].x, pts[0].y)
    first = 1
  elif pts[n - 1].onCurve:
    start = (pts[n - 1].x, pts[n - 1].y)
    last = n - 2
  else:
    start = midpoint(pts[0], pts[n - 1])
  cb(DrawOp(kind: moveTo, to: start))
  var
    hasCtrl = false
    ctrl: DrawPoint
  for i in first .. last:
    let p = pts[i]
    if p.onCurve:
      if hasCtrl:
        cb(DrawOp(kind: quadraticTo, qCtrl: ctrl, qTo: (p.x, p.y)))
        hasCtrl = false
      else:
        cb(DrawOp(kind: lineTo, to: (p.x, p.y)))
    else:
      if hasCtrl:
        let m = midpoint((ctrl.x, ctrl.y, false), p)
        cb(DrawOp(kind: quadraticTo, qCtrl: ctrl, qTo: m))
      ctrl = (p.x, p.y)
      hasCtrl = true
  if hasCtrl:
    cb(DrawOp(kind: quadraticTo, qCtrl: ctrl, qTo: start))
  cb(DrawOp(kind: closePath))

proc emitAutohinted(contours: seq[HintedContour], cb: proc(op: DrawOp) {.closure.}) =
  # Autohinted points keep the decoded outline's layout (explicit
  # on-curve points, one off-curve point per quadratic, two per
  # cubic), which `replayOutline` already reads.
  var o = GlyphOutline(contours: newSeq[OutlineContour](contours.len))
  for ci, c in contours:
    var pts = newSeq[OutlinePoint](c.pts.len)
    for k, p in c.pts:
      pts[k] = OutlinePoint(x: p.x, y: p.y, onCurve: p.onCurve)
    o.contours[ci] = OutlineContour(points: pts, closed: true)
  replayOutline(o, cb)

proc scaleCoord(v: int32, factor: float64): int32 =
  let s = float64(v) * factor
  if s >= float64(int32.high):
    int32.high
  elif s <= float64(int32.low):
    int32.low
  else:
    roundHalfAway(s)

proc drawUnhinted(
    f: ShaperFont, gid: GlyphId, ppem: float64, cb: proc(op: DrawOp) {.closure.}
): bool =
  let upem = f.unitsPerEm
  if upem == 0:
    return false
  let k = ppem * 64.0 / float64(upem)
  proc sp(p: DrawPoint): DrawPoint =
    (scaleCoord(p.x, k), scaleCoord(p.y, k))

  var emitted = false
  let ok = f.drawGlyph(
    gid,
    proc(op: DrawOp) =
      emitted = true
      case op.kind
      of moveTo:
        cb(DrawOp(kind: moveTo, to: sp(op.to)))
      of lineTo:
        cb(DrawOp(kind: lineTo, to: sp(op.to)))
      of quadraticTo:
        cb(DrawOp(kind: quadraticTo, qCtrl: sp(op.qCtrl), qTo: sp(op.qTo)))
      of cubicTo:
        cb(DrawOp(kind: cubicTo, c1: sp(op.c1), c2: sp(op.c2), cTo: sp(op.cTo)))
      of closePath:
        cb(op),
  )
  ok and emitted

proc tryAutohint(
    f: ShaperFont,
    gid: GlyphId,
    ppem: float64,
    t: Target,
    cb: proc(op: DrawOp) {.closure.},
): bool =
  let (ok, contours) = hintGlyph(f, gid.value, float32(ppem), t)
  if not ok:
    return false
  emitAutohinted(contours, cb)
  true

proc drawHintedGlyph*(
    f: ShaperFont,
    gid: GlyphId,
    ppem: float64,
    cb: proc(op: DrawOp) {.closure.},
    target = smoothTarget(smLight),
    engine = heAuto,
): HintOutcome =
  ## Draws glyph `gid` hinted for `ppem` pixels per em. Points are 26.6
  ## device pixels (divide by 64), y up, glyph origin at 0,0.
  ## Use `smoothTarget(smFull)` to fit both axes for grayscale rendering. Falls back
  ## to the unhinted outline when the chosen hinter declines the glyph
  ## or size; returns `hoMissing` without drawing for a pixel size
  ## outside (0, `maxHintPpem`] or a glyph without a usable outline.
  if f.isNil or not (ppem > 0.0 and ppem <= maxHintPpem):
    return hoMissing
  case engine
  of heNone:
    discard
  of heAutohint:
    if tryAutohint(f, gid, ppem, target, cb):
      return hoAutohint
  of heAuto, heInterpreter:
    let r = hintGlyphTT(f, gid.value, ppem, target)
    case r.status
    of tsOk:
      var emitted = false
      for c in r.contours:
        if c.pts.len > 0:
          emitTrueTypeContour(c.pts, cb)
          emitted = true
      if emitted:
        return hoInterpreter
    of tsOff:
      discard
    of tsNone:
      if engine == heAuto and tryAutohint(f, gid, ppem, target, cb):
        return hoAutohint
  if drawUnhinted(f, gid, ppem, cb): hoUnhinted else: hoMissing
