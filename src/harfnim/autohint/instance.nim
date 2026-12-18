## Per-font autohint state, mirroring skrifa `LocatedState`.
##
## Copies of a `ShaperFont` share its `ttTag`; each thread keeps one cached
## `UnscaledStyleMetrics` per tag plus variation coordinates, recomputing
## when the location changes. Metrics are expensive (they scan std chars and blue
## strings) but invariant for a given location, so every glyph reuses them.

import std/tables
import std/options
import ../draw
import ../buffer
import ../font
import ./types
import ./outline
import ./metrics
import ./hinter

type CachedMetrics = object
  upem: int32
  coords: seq[float32]
  metrics: UnscaledStyleMetrics
  valid: bool

var metricCache {.threadvar.}: Table[int, CachedMetrics]
  # Per thread: callers may hint on several threads at once.

proc clearThreadAutohintCache*() =
  ## Releases the calling thread's cached autohint metrics.
  reset(metricCache)

proc sameCoords(a, b: seq[float32]): bool =
  if a.len != b.len:
    return false
  for i in 0 ..< a.len:
    if a[i] != b[i]:
      return false
  true

proc getUnscaled*(f: ShaperFont): tuple[ok: bool, m: UnscaledStyleMetrics] =
  let key = f.ttTag
  let upem = int32(f.unitsPerEm)
  if metricCache.hasKey(key):
    let c = metricCache[key]
    if c.valid and c.upem == upem and sameCoords(c.coords, f.varCoords):
      return (true, c.metrics)
  let m = computeUnscaled(f)
  metricCache[key] =
    CachedMetrics(upem: upem, coords: f.varCoords, metrics: m, valid: true)
  (true, m)

type HintedContour* = object
  pts*: seq[tuple[x, y: int32, onCurve: bool]]

proc hintGlyph*(
    f: ShaperFont, gid: uint32, ppem: float32, t: Target
): tuple[ok: bool, contours: seq[HintedContour]] =
  ## Hint one glyph at `ppem` device pixels. Returns 26.6 device points
  ## (y-up, glyph origin at 0,0). `ok=false` means fall back to raw.
  let go = f.glyphOutline(newGlyphId(gid))
  if go.isNone:
    return (false, @[])
  let g = go.get
  if g.contours.len == 0:
    return (false, @[])
  let (mok, um) = getUnscaled(f)
  if not mok:
    return (false, @[])
  # Empty blues (symbol/test fonts) still allow stem hinting; only the
  # blue anchoring pass goes idle. Real text fonts always carry blues.
  let upem = int32(f.unitsPerEm)
  let sc = newScale(ppem, upem, false, t)
  # Small-size early-out mirrors tile gate: below ~10px blues deactivate
  # anyway; hinting still runs (cheap) so phases stay consistent.
  let sm = scaleStyle(um, sc)
  var ah = AhOutline()
  let adv = f.font.hAdvance(gid)
  ah.fillFromGlyph(g, upem, adv)
  if ah.points.len == 0:
    return (false, @[])
  ah.scaleOutline(sm.scale)
  discard ah.hintOutline(um, sm)
  # Repack into contours using stored ranges.
  var outc = newSeq[HintedContour](ah.contours.len)
  for ci, c in ah.contours:
    var pts = newSeq[tuple[x, y: int32, onCurve: bool]](c.lastIx - c.firstIx + 1)
    var k = 0
    for ix in c.firstIx .. c.lastIx:
      pts[k] = (ah.points[ix].x, ah.points[ix].y, ah.points[ix].onCurve)
      inc k
    outc[ci] = HintedContour(pts: pts)
  (true, outc)
