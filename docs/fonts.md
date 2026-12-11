# Fonts

## SfntFont (`src/harfnim/sfnt.nim`)

`SfntFont` is a `ref` holding the raw bytes plus parsed directory data:

* Table directory (`TableEntry` list), `unitsPerEm`, glyph and metrics counts.
* `cmap` offsets including format 14, names, fvar axes, avar maps.
* HVAR, VVAR, MVAR, and GDEF variation stores and delta maps.
* `locaCache` for glyph offsets.

Parsing raises only `FontError` (`src/harfnim/error.nim`). Malformed
subtables generally skip the subtable instead of failing the table.

Key procs: `parseFont`, `tableData`, `mapUnicode`, `mapUnicodeVariant`,
`hAdvance`, `vAdvance`, advance deltas, `mvarDelta`, hhea/vhea readers,
`glyphBoundsUnscaled`, `drawGlyph`.

## ShaperFont (`src/harfnim/font.nim`)

`ShaperFont` is the shaping handle (HarfBuzz `hb_font_t` equivalent):

* `font`: parsed `SfntFont`.
* `scale`: integer scale from `src/harfnim/scale.nim`.
* `varCoords`: normalized variation coordinates.
* `outlineCache`: bounded, shared through copies.
* `layout`: `LayoutTables` ref caching parsed GSUB, GPOS, and kern.

Sharing is observable: `setScale`, `setScaleSeparate`, and
`setVariations` mutate the shared object. Callers needing isolation
create separate shapers with `newShaperFont`.

Key procs:

* `newShaperFont`, `cachedGsub`, `cachedGpos`, `cachedKern`.
* `nominalGlyph`, `nominalGlyphs`, `variationGlyph`, `hasGlyph`.
* `hAdvance`, `vAdvance`, `glyphExtents`, `glyphBoundsComputedCached`.
* `drawGlyph`, `glyphOutline` (cached), `normalizeContextFor`.
* `isVaried`, `normalizedCoords`.

## Scale (`src/harfnim/scale.nim`)

Integer scaling of advances, offsets, and extents from font units.
Includes clamping helpers used by the positioning path.

## Variations

* `variations.nim`: fvar axes plus avar remapping, coordinate normalization.
* `varstore.nim`: item variation store, `DeltaSetIndexMap`, scalar support.
* `gvar.nim`: glyph outline deltas with phantom handling.
* HVAR and VVAR advance deltas; GDEF store deltas for GPOS `ValueRecord`.
* MVAR value records plus `mvarDelta`; `hMetrics`/`vMetrics` expose the
  varied, scaled hhea/vhea ascender, descender, and line gap.
* `setVariations` replaces the outline cache handle so copies keep
  correct per location caches.

## Outlines

* `glyf.nim`: simple and composite TrueType outlines.
* `cff.nim`: CFF Top, INDEX, DICT, private, FDSelect, Type 2 interpreter
  (subrs, flex, CID, seac, CFF2 blend).
* `draw.nim`: `DrawOp` builder, bounded cache, bounds computation.
* Outlines are cached unscaled by glyph id; malformed results are cached
  too so failures stay cheap.
* `glyphExtents` prefers header bounds, falling back to decoded outline
  bounds for composites, CFF, and varied locations.

## Hinted outlines (`src/harfnim/hinted.nim`)

`drawHintedGlyph(font, gid, ppem, cb)` draws a glyph grid-fitted for a
pixel size. Points are 26.6 fixed-point device pixels (divide by 64),
y up, with the glyph origin at 0,0.

```nim
var ops: seq[DrawOp]
let outcome = font.drawHintedGlyph(gid, 13.0,
  proc(op: DrawOp) = ops.add(op))
if outcome.drawn:
  discard # hoInterpreter, hoAutohint or hoUnhinted
```

* `engine = heAuto` (default) runs the font's TrueType bytecode when it
  has `fpgm` or `prep`, and the automatic hinter otherwise, as skrifa's
  `AutoFallback` does. `heInterpreter`, `heAutohint` and `heNone` force
  one path.
* `target = smoothTarget(smLight)` (default) fits the vertical axis
  and suits fractional horizontal pen positions. The interpreter runs as
  FreeType's v40 interpreter does, with ClearType backward compatibility
  ignoring most horizontal moves.
* `smoothTarget(smFull)` fits both axes for grayscale rendering. The
  interpreter runs as FreeType's v35 grayscale interpreter does: glyph
  programs may move points horizontally, `GETINFO` reports version 35
  with the grayscale bit and no ClearType bits, and composite offsets
  marked `ROUND_XY_TO_GRID` round on both axes. The autohinter snaps
  stems on both axes. Both modes leave shaping advances unhinted.
* A size the font's `gasp` or `prep` excludes from hinting, or a glyph
  the hinter declines, is drawn unhinted at the same scale
  (`hoUnhinted`). A pixel size outside (0, `maxHintPpem`] or a glyph
  without a usable outline draws nothing (`hoMissing`).
* Interpreter and autohinter output match FreeType's light-target
  outlines for the Helvetica glyphs tested in `tests/test_ttsession.nim`.
  Full-mode interpreter output matches FreeType 2.15 with
  `interpreter-version` 35 and `FT_LOAD_TARGET_NORMAL` point for point
  for Helvetica, Ubuntu, Verdana, Tahoma, Trebuchet MS and Arial Bold
  (24 Latin glyphs at 9 to 24 ppem). A few glyphs with diagonal stems in
  Courier New, Georgia, Times New Roman and Arial Italic still differ;
  mono mode shows the same differences against FreeType v40.
