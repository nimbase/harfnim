## bench_font: hot paths of one font handle.
##
## Times font construction, cmap lookups, cached outline reads, cached
## extents and shaping one paragraph, each as the median of several
## rounds. With `--threads:N` it then shapes the paragraph and reads
## cached outlines on N threads. Compare a font parsed on each worker
## with copies of one font already shaped on the main thread. The first
## shape includes worker-side font setup. Warm samples exclude it.
##
## ```sh
## nim c -d:release --mm:arc --path:src --out:/tmp/bench-font tools/bench_font.nim
## /tmp/bench-font /path/to/Font.ttf --threads:4
## ```

import std/[algorithm, monotimes, options, os, strformat, strutils, times, typedthreads]

import harfnim

const Paragraph =
  "Typography shapes how a page reads long before anyone notices the " &
  "letters themselves. Kerning closes the gap in AV and To, ligatures " &
  "join fi and fl, and marks settle above and below their bases. A " &
  "shaper turns those decisions into glyph ids and positions, one run " &
  "at a time, and it must do so quickly enough that scrolling a long " &
  "document never stutters. Fonts carry hundreds of lookups, so the " &
  "engine parses only what each script needs and keeps the results for " &
  "the next paragraph."

const Rounds = 7

proc median(xs: var seq[float]): float =
  xs.sort()
  xs[xs.len div 2]

proc report(label, unit: string, m: float) =
  if unit == "us":
    echo &"{label:<34} {m / 1000.0:>10.3f} us"
  else:
    echo &"{label:<34} {m:>10.2f} ns"

template timeRounds(label, unit: string, perRound: int, body: untyped) =
  var samples: seq[float]
  for round in 0 ..< Rounds:
    let t0 = getMonoTime()
    body
    samples.add(float((getMonoTime() - t0).inNanoseconds) / float(perRound))
  report(label, unit, median(samples))

var sinkValue: int

proc benchFont(path: string) =
  let data = readFile(path)
  var bytes = newSeq[uint8](data.len)
  if data.len > 0:
    copyMem(addr bytes[0], unsafeAddr data[0], data.len)
  echo &"font: {path.extractFilename} ({data.len} bytes)"

  timeRounds("parseFont + newShaperFont", "us", 200):
    for i in 0 ..< 200:
      let sf = newShaperFont(parseFont(bytes))
      sinkValue += int(sf.unitsPerEm)

  let face = parseFont(bytes)
  let font = newShaperFont(face)
  var cps: seq[uint32]
  for cp in 0x20u32 .. 0x7Eu32:
    cps.add cp
  for cp in 0xA0u32 .. 0x17Fu32:
    cps.add cp
  for cp in 0x400u32 .. 0x44Fu32:
    cps.add cp

  const lookupLoops = 20_000
  timeRounds("mapUnicode (cached)", "ns", lookupLoops * cps.len):
    for i in 0 ..< lookupLoops:
      for cp in cps:
        let g = face.mapUnicode(cp)
        if g.isSome:
          sinkValue += int(g.get.value)

  var gids: seq[GlyphId]
  for cp in cps:
    let g = font.nominalGlyph(cp)
    if g.isSome and g.get notin gids:
      gids.add g.get
  if gids.len > 200:
    gids.setLen(200)
  if gids.len == 0:
    quit("No benchmark glyphs found in " & path)
  for g in gids:
    discard font.glyphOutline(g)

  const outlineLoops = 2_000
  timeRounds("glyphOutline (cached)", "ns", outlineLoops * gids.len):
    for i in 0 ..< outlineLoops:
      for g in gids:
        let o = font.glyphOutline(g)
        if o.isSome:
          sinkValue += o.get.contours.len

  var ops = 0
  let countOps = proc(op: DrawOp) =
    inc ops
  timeRounds("drawGlyph (cached)", "ns", outlineLoops * gids.len):
    for i in 0 ..< outlineLoops:
      for g in gids:
        discard font.drawGlyph(g, countOps)
  sinkValue += ops

  timeRounds("glyphExtents", "ns", outlineLoops * gids.len):
    for i in 0 ..< outlineLoops:
      for g in gids:
        let e = font.glyphExtents(g)
        if e.isSome:
          sinkValue += int(e.get.width)

  let features = withDefaultFeatures([])
  var buf = newBuffer()
  # First shape on a fresh font: includes lazy table and lookup parsing.
  timeRounds("shape paragraph (fresh font)", "us", 20):
    for i in 0 ..< 20:
      let fresh = newShaperFont(face)
      buf.clear()
      buf.pushStr(Paragraph)
      fresh.shape(buf, features)
      sinkValue += buf.len
  timeRounds("shape paragraph (warm)", "us", 200):
    for i in 0 ..< 200:
      buf.clear()
      buf.pushStr(Paragraph)
      font.shape(buf, features)
      sinkValue += buf.len

type
  Sample = object
    firstShape, warmShape, outline: float
    glyphs, contours: int

  ThreadJob = object
    bytes: ptr seq[uint8]
    font: ShaperFont
    sample: ptr Sample

proc threadWorker(job: ThreadJob) {.thread.} =
  const
    shapes = 200
    outlineReads = 1_000
  # The shaping and drawing callback types carry no gcsafe effect.
  {.cast(gcsafe).}:
    defer:
      clearThreadHintCaches()
    var t0 = getMonoTime()
    let font =
      (if job.bytes == nil: job.font
      else: newShaperFont(parseFont(job.bytes[])))
    let features = withDefaultFeatures([])
    var buf = newBuffer()
    buf.pushStr(Paragraph)
    font.shape(buf, features)
    job.sample.firstShape = float((getMonoTime() - t0).inNanoseconds)
    job.sample.glyphs = buf.len

    t0 = getMonoTime()
    for i in 0 ..< shapes:
      buf.clear()
      buf.pushStr(Paragraph)
      font.shape(buf, features)
    job.sample.warmShape = float((getMonoTime() - t0).inNanoseconds) / float(shapes)

    var gids: seq[GlyphId]
    for cp in 0x20u32 .. 0x7Eu32:
      let g = font.nominalGlyph(cp)
      if g.isSome and g.get notin gids:
        gids.add g.get
        discard font.glyphOutline(g.get)
    if gids.len > 0:
      var n = 0
      t0 = getMonoTime()
      for i in 0 ..< outlineReads:
        for g in gids:
          let o = font.glyphOutline(g)
          if o.isSome:
            n += o.get.contours.len
      job.sample.outline =
        float((getMonoTime() - t0).inNanoseconds) / float(outlineReads * gids.len)
      job.sample.contours = n

proc benchThreads(path: string, threadCount: int) =
  let data = readFile(path)
  var bytes = newSeq[uint8](data.len)
  if data.len > 0:
    copyMem(addr bytes[0], unsafeAddr data[0], data.len)
  echo &"{threadCount} threads: {path.extractFilename}"
  let shared = newShaperFont(parseFont(bytes))
  var buf = newBuffer()
  buf.pushStr(Paragraph)
  shared.shape(buf, withDefaultFeatures([]))
  var expectedContours: Option[int]
  for ownFont in [true, false]:
    var firstSamples, shapeSamples, outlineSamples: seq[float]
    for round in 0 ..< Rounds:
      var threads = newSeq[Thread[ThreadJob]](threadCount)
      var samples = newSeq[Sample](threadCount)
      for i in 0 ..< threadCount:
        var job = ThreadJob(sample: addr samples[i])
        if ownFont:
          job.bytes = addr bytes
        else:
          job.font = shared
        createThread(threads[i], threadWorker, job)
      joinThreads(threads)
      for sample in samples:
        doAssert sample.glyphs == buf.len
        if expectedContours.isNone:
          expectedContours = some(sample.contours)
        doAssert sample.contours == expectedContours.get
        firstSamples.add sample.firstShape
        shapeSamples.add sample.warmShape
        if sample.outline > 0:
          outlineSamples.add sample.outline
    let label = (if ownFont: "font per thread" else: "copies of one font")
    report(&"  first shape, {label}", "us", median(firstSamples))
    report(&"  warm shape, {label}", "us", median(shapeSamples))
    if outlineSamples.len > 0:
      report(&"  glyphOutline, {label}", "ns", median(outlineSamples))

proc main() =
  var paths: seq[string]
  var threadCount = 0
  for arg in commandLineParams():
    if arg.startsWith("--threads:"):
      threadCount = parseInt(arg["--threads:".len .. ^1])
      if threadCount < 1:
        quit("Expected a positive thread count")
    elif arg.startsWith("--"):
      quit("Unknown option " & arg)
    else:
      paths.add arg
  if paths.len == 0:
    quit("Usage: bench_font FONT... [--threads:N]")
  echo &"Nim {NimVersion}, median of {Rounds} rounds"
  for path in paths:
    benchFont(path)
  if threadCount > 0:
    for path in paths:
      benchThreads(path, threadCount)
  if sinkValue == 42:
    echo ""

main()
