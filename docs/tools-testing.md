# Tools and testing

## hr-shape

`tools/hr_shape.nim` is an hb-shape compatible CLI for manual checks:

```sh
clue build tools/hr_shape.nim --out:/tmp/hr-shape
/tmp/hr-shape Arial.ttf "مرحبا" --font-size=1000
/tmp/hr-shape Arial.ttf "AVfi" --font-size=1000 --features=kern,liga
```

Output matches `hb-shape --no-glyph-names --utf8-clusters`:
`[gid=cluster@dx,dy+ax,ay|...]` with numeric ids and UTF-8 byte clusters.
Like hb-shape, it enables the default feature set unless a feature is
mentioned explicitly.

## Conformance

`tools/conformance.nim` shapes a font, text, and feature matrix with
both hr-shape and the system hb-shape and compares exact output:

```sh
clue build tools/conformance.nim --out:/tmp/conformance
/tmp/conformance --hr-shape /tmp/hr-shape
/tmp/conformance --hr-shape /tmp/hr-shape --only "مرحبا"
```

Current status: 484 pass, 0 fail, 20 expected fail (fallback mark
positioning on fonts without usable Arabic mark data).

## Language tag data

The checked-in OpenType language table records the HarfBuzz version used
to generate it. Install that version to reproduce the table, then run
the standalone generator:

```sh
nim c -d:ssl --out:/tmp/gen-language-tags tools/gen_language_tags.nim
/tmp/gen-language-tags > /tmp/harfnim-language-data.nim
```

The generator looks for the shared library using the system loader and
`pkg-config`. Pass the library path as the first argument to select an
installation. The generator downloads the matching HarfBuzz `COPYING`
file. To regenerate offline, pass the matching local `COPYING` file as the
second argument. An offline build can omit `-d:ssl`. Review the generated
file before replacing `src/harfnim/ot/language_data.nim`.

## Bench

`tools/bench_shape.nim` is a synthetic micro benchmark with no external
fonts:

* 500k coverage raw lookups per second.
* 5k ASCII shapes.
* 200 lookup GSUB probe: header only parse, first lookup cost, and full
  touch cost, showing what lazy parsing skips.

```sh
clue build tools/bench_shape.nim --out:/tmp/bench-shape
/tmp/bench-shape
```

Recent numbers on this machine: about 24 to 25M coverage lookups per
second, about 14 to 15k ASCII shapes per second, header only GSUB parse
44us for 200 lookups versus 494us to touch all of them.

## Shared font benchmark

```sh
nim c -d:release --mm:arc --path:src --out:/tmp/bench-font tools/bench_font.nim
/tmp/bench-font /path/to/Font.ttf --threads:4
```

The benchmark times parsing, character mapping, outlines, extents and
paragraph shaping. With `--threads:N`, it compares workers parsing
their own font from memory with workers receiving copies of one font
already used on the main thread. The first shape includes worker-side
font setup and lazy layout parsing. It excludes disk I/O, thread
creation and work done on the main thread. Warm shaping and cached
outline reads are measured separately. Each result is the median across
workers and seven rounds.

To check concurrent shaping and drawing against single-threaded results,
run `nim c -r tests/test_threads.nim`. The test uses ARC and a synthetic
variable font with GSUB and GPOS lookups.

## Cached article benchmark

`tools/bench_article.nim` compares HarfNim with the HarfBuzz shared library
using an original article bundled with the benchmark. Both engines shape
the same UTF-8 paragraphs with the same font. The build needs Nim and the
usual C toolchain. Running the benchmark requires HarfBuzz.

```sh
nim c -d:release --mm:arc --path:src --out:/tmp/bench-article tools/bench_article.nim
/tmp/bench-article /path/to/Font.ttf
```

If the library is outside the system's search path, pass its full path when
building. For example, with Homebrew on macOS:

```sh
nim c -d:release --mm:arc --path:src --out:/tmp/bench-article \
  "-d:HarfBuzzLib=$(brew --prefix harfbuzz)/lib/libharfbuzz.dylib" tools/bench_article.nim
```

`-d:release` builds the shaping code without runtime checks. Add
`-d:harfnimChecked` to measure it with them, and `--panics:on` for
applications that treat defects as fatal. See [Performance](performance.md) for what each
mode turns off. `-d:danger` also drops the checks in the font parsers,
so it is only a reference point.

Use `--article:/path/to/article.txt` to shape a saved UTF-8 article. Put one
paragraph on each line and leave blank lines between paragraphs if desired.
The benchmark uses English language settings and the first face in the
font file. The default is ten measured runs per engine. Set `--runs:N` to
change that count.

Each run creates a fresh font from the same in-memory bytes. The first
article pass includes buffer creation and any work the engine defers until
shaping. The warm pass reuses that font and buffer. The benchmark discards
three warm-up runs per engine, alternates engine order, and reports the
median and range in milliseconds. Use the same article, font file, build
flags, and HarfBuzz version when comparing revisions.

The glyph totals help spot workload differences. This measures font
initialization and shaping. It complements the conformance suite's
glyph-by-glyph comparisons.

## Tests

`clue test` runs all suites. Release builds drop
the checks and `assert`s in shaping code, so run the suites in debug as
well as `-d:release` (and under AddressSanitizer when changing index
logic):

* `test_buffer`, `test_unicode`, `test_normalize`, `test_font`.
* `test_ot_gsub`, `test_ot_gpos`, `test_ot_kern`, `test_ot_wide`.
* `test_ot_arabic`, `test_ot_syllabic`, `test_shape`.
* `test_shaper_hebrew`, `test_shaper_hangul`, `test_shaper_thai`,
  `test_shaper_indic`.
* `test_outline`, `test_variations`, `test_threads`, `test_subset`, `test1`.

Conventions: synthetic fonts built in code (`putU16`, `buildCmap`,
`baseTables`, `buildFontRaw`, `shapeGids` are duplicated per test file
by convention), no binary fixtures, malformed tables are skipped, and
`FontError` is raised only at parse time.
