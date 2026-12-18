# Performance

These are the rules that keep shaping fast, plus the current numbers.

## Sharing instead of copying

* `SfntFont`, `ShaperFont`, `GsubData` and `GposData` are value handles.
  Copying them increments atomic reference counts on thetos `Box`
  containers. Large byte arrays and parsed tables stay in those boxes.
* A shaper and its copies share the results of `cachedGsub`, `cachedGpos`
  and `cachedKern`. A `OnceCell` (`src/harfnim/oncecell.nim`) publishes
  each lazy result once. Readers pay one acquire load. If two threads
  parse concurrently, both use the first published result.
* Keep Nim refs and closures out of shared font state. The ARC build of
  `tests/test_threads.nim` checks this by storing a `ShaperFont` in a
  thetos `Atom`.
* Each thread keeps up to 32 outline caches with up to 256 glyphs per
  shaper and variation location. Local reads avoid contention on a
  shared reference count during drawing. The
  [font benchmark](tools-testing.md#shared-font-benchmark) measures
  first use separately from cached reads.

## Lazy lookup parsing

* `parseGsub` and `parseGpos` (font path) parse scripts and features
  eagerly but defer lookup bodies.
* `getGsubLookup` and `getGposLookup` parse and cache on first use;
  `FontError` yields an empty placeholder so indices stay aligned.
* `parseGsubTable` and `parseGposTable` (raw bytes path) stay eager.
* The `.lookups` sequence is empty for lazy tables. For a borrowed
  lookup use `gsubLookup` or `gposLookup`. Bounds use `gsubLookupCount`
  and `gposLookupCount`.

Measured effect (`tools/bench_shape.nim`, 200 lookup synthetic GSUB):
header only parse 44us, first lookup 22us, all lookups 494us. Shaping
that touches one script lookup skips most parse work.

## Hot path rules

* Coverage uses `coverageIndexRaw` (`int`, -1 on miss) instead of
  `Option` in per glyph matching.
* Context matchers take `openArray` for ids and coverages; format 3
  slices use `toOpenArray` and empty `[]`, with no dummy seq or slice
  copies.
* Indic would substitute probing takes `openArray` and uses stack
  arrays (`[virama, consonant]`) instead of per glyph `@[]`.
* LangSys resolves once per shape (`gsubLangSys`, `gposLangSys`);
  per feature lookups reuse it instead of rebuilding feature lists.
* Feature masks share `allocMaskBit` (`src/harfnim/ot/maskbits.nim`).
* `Buffer.enlarge` grows geometrically under `maxLen`; parsers use
  `newSeqOfCap` where counts are known.
* `FontError` stays on the parse path; shaping avoids exceptions and
  per glyph allocations (`positions` is the necessary exception on
  match attempts).

## Acceleration structures

These follow HarfBuzz and are built once, when a table or lookup is parsed:

* Every GSUB and GPOS lookup gets an `InputFilter` from the coverages
  that can start a match. It is a glyph range plus a bitset when the
  span is at most 4096 glyphs, and a three-word glyph digest otherwise.
  Scans skip glyphs the filter rejects.
* GSUB also keeps a digest of the glyphs in the buffer and skips whole
  lookups whose filter cannot match any of them.
* Feature masks for global features are set once per stage, not once
  per feature.
* Format 2 and 4 class definitions spanning at most 4096 glyphs become
  flat arrays.
* The cmap subtable is validated once and then read without per-read
  checks; a 256-entry direct-mapped cache sits in front of it.
* Advances read `hmtx` directly and skip variation deltas when no
  coordinates are set.
* `morx` class lookups become dense arrays. Each subtable keeps a digest
  of the glyphs that can start an action (HarfBuzz's
  `collect_initial_glyphs`), and subtables that cannot match the buffer
  are skipped. Runs of glyphs whose start-state entry does nothing are
  passed in one step.
* `kern` format 0 subtables index their sorted pairs by left glyph, so a
  lookup searches only that glyph's partners.
* `Buffer.clear` keeps its storage, and the Latin-1 general category
  table is computed at compile time.

## Build modes and runtime checks

Runtime checks cost more in Nim than the compare instructions suggest. A
proc that may raise a `Defect` reads the thread-local error flag and
branches after each call that may raise. Index, range and overflow
checks make almost every proc "may raise". Turning off one family saves
about 5%, but turning all of them off saves about 40%, because the
plumbing goes away.

* `-d:release` and `-d:danger` turn runtime checks off in shaping code
  that works on data the parsers already validated (the
  `uncheckedShaping` constant in `buildmode.nim`): buffer, shape,
  font (except the GDEF class reader), unicode, scale, normalize,
  `ot/apply`, `ot/context`, `ot/map` and `ot/featuremap`, plus the
  lookup procs in `ot/coverage`, `kern`, `sfnt` (cmap and advances),
  `gsub` and `gpos`, and the `morx` class lookups and state machine.
  Font parsers keep their checks. Every index in that code is checked
  against the length of the array it reads, so a hostile font, a
  hand-built lookup or a bad `Buffer` field fails the buffer instead of
  reading out of bounds. Public shaping entry points call
  `Buffer.checkSpans` first. These modules also build with `-fwrapv`,
  so an overflow in position math wraps instead of being undefined
  behavior in C.
* Debug builds, and any build with `-d:harfnimChecked`, keep every check.
  Use `-d:harfnimChecked` when a release build misbehaves.
* `-d:danger` also turns checks off in the parsers. Do not use it on
  fonts you do not trust.
* `--panics:on` turns defects into aborts. It saves the plumbing for
  procs that can only raise defects, so it helps release builds too, but
  it changes what a failure looks like.
* `-d:lto` lets the C compiler inline across modules. Nim compiles each
  module into its own C file, so small accessors need `{.inline.}`.

`{.push checks: off.}` also turns off `assert`. Inside the unchecked
regions, an invariant that protects an index must be an `if` that calls
`indexFailed` (or returns), never an `assert`.

## Current baseline

`tools/bench_article.nim`, 30 runs, medians in milliseconds per article
pass, on an Apple Silicon Mac with HarfBuzz 15.1.0 built by Homebrew. The
HarfBuzz column comes from the same run. Treat differences under about
5% as noise.

| Font | Build | First pass | Warm pass | HarfBuzz warm |
| --- | --- | ---: | ---: | ---: |
| Arial (GSUB/GPOS) | `-d:release -d:harfnimChecked` | 0.384 | 0.340 | 0.208 |
| Arial | `-d:release` | 0.318 | 0.265 | 0.233 |
| Arial | `+ --panics:on` | 0.286 | 0.234 | 0.234 |
| Arial | `-d:danger` | 0.272 | 0.242 | 0.233 |
| Helvetica (morx/kern) | `-d:release -d:harfnimChecked` | 0.612 | 0.411 | 0.409 |
| Helvetica | `-d:release` | 0.465 | 0.299 | 0.403 |
| Helvetica | `+ --panics:on` | 0.447 | 0.293 | 0.400 |
| Helvetica | `-d:danger` | 0.430 | 0.284 | 0.405 |

HarfBuzz's first pass is 0.26 (Arial) and 0.41 (Helvetica). HarfNim's
first pass still parses each lookup it uses, while HarfBuzz reads lookups
in place. Font setup (copying and indexing the bytes) adds 0.02 to
0.07 ms, against almost nothing for HarfBuzz.

Conformance against `hb-shape`: 504 pass, 0 fail, with and without
`-d:harfnimChecked`.

Older micro numbers from `tools/bench_shape.nim`: about 24 to 25M raw
coverage lookups per second and 14 to 15k ASCII shapes per second.

## When adding code

* Keep large tables inside a thetos `Box` and borrow them with `lent`.
  Adding `seq` fields directly to frequently copied handles would
  introduce deep copies.
* New matchers take `openArray`; new probes avoid `@[]` in loops.
* New features resolve LangSys once, then reuse it.
* New lookup access goes through the lazy getters.
* Add or extend a `bench_shape` probe when changing parse or match code.
* In hot modules, define procs before their callers. A forward
  declaration hides that the proc never raises, and every caller then
  checks the error flag after calling it.
* New shaping code checks each index against the length of the array
  it reads. It does not rely on another field (such as `Buffer.len` or a
  lookup's `order`) being consistent: those fields are public.
* Run the tests in debug (all checks and asserts) as well as
  `-d:release`, and under AddressSanitizer when changing index logic.
  `tests/test_misuse.nim` covers out-of-range public values.
