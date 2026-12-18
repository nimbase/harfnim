import std/options

import ../buildmode
import ../oncecell
import ../sfnt
import ./coverage

export coverage

const
  LookupRightToLeft* = 0x0001u16
  LookupIgnoreBaseGlyphs* = 0x0002u16
  LookupIgnoreLigatures* = 0x0004u16
  LookupIgnoreMarks* = 0x0008u16
  LookupUseMarkFilteringSet* = 0x0010u16
  LookupMarkAttachmentTypeMask* = 0xFF00u16
  LookupIgnoreFlags* = 0x000Eu16

  GsubSingleSubst* = 1u16
  GsubMultipleSubst* = 2u16
  GsubAlternateSubst* = 3u16
  GsubLigatureSubst* = 4u16
  GsubContextSubst* = 5u16
  GsubChainedContextSubst* = 6u16
  GsubExtensionSubst* = 7u16
  GsubReverseChainSubst* = 8u16

  MaxNestingLevel* = 64
  MaxContextLength* = 64

type
  LangSys* = object
    ## Language system with its feature list.
    requiredFeature*: uint16
    ## Required feature index or 0xFFFF.
    featureIndices*: seq[uint16]
    ## Feature indices for this language.

  ScriptTable* = object
    ## Script record with language systems.
    defaultLang*: Option[LangSys]
    ## Default language system.
    langSys*: seq[tuple[tag: uint32, lang: LangSys]]
    ## Named language systems.

  SingleSubstKind* = enum
    ## Single substitution storage.
    ssDelta
    ## Delta offset form.
    ssArray
    ## Explicit substitute list form.

  SingleSubst* = object
    ## Single glyph substitution.
    ## Discriminated by kind.
    coverage*: Coverage
    ## Covered first glyphs.
    wide*: bool
    ## True for 24 bit ids.
    case kind*: SingleSubstKind
    of ssDelta:
      delta*: int32
      ## Delta added to the glyph id.
    of ssArray:
      substitutes*: seq[uint32]
      ## Substitute per coverage index.

  MultipleSubst* = object
    ## One to many substitution.
    coverage*: Coverage
    ## Covered first glyphs.
    sequences*: seq[seq[uint32]]
    ## Replacement sequences per coverage index.

  AlternateSubst* = object
    ## Alternate substitution.
    coverage*: Coverage
    ## Covered first glyphs.
    sets*: seq[seq[uint32]]
    ## Alternate sets per coverage index.

  Ligature* = object
    ## One ligature entry.
    ligGlyph*: uint32
    ## Ligature glyph id.
    components*: seq[uint32]
    ## Component glyph ids after the first.

  LigatureSubst* = object
    ## Ligature substitution set.
    coverage*: Coverage
    ## Covered first components.
    sets*: seq[seq[Ligature]]
    ## Ligature sets per coverage index.

  GsubLookupKind* = enum
    ## GSUB subtable kind.
    lkSingle
    ## Single substitution.
    lkMultiple
    ## Multiple substitution.
    lkAlternate
    ## Alternate substitution.
    lkLigature
    ## Ligature substitution.
    lkContext
    ## Contextual substitution.
    lkChain
    ## Chained contextual substitution.
    lkReverse
    ## Reverse chaining substitution.
    lkOther
    ## Unsupported lookup type.

  LookupEntry* = tuple[kind: GsubLookupKind, index: int]
    ## Subtable reference in application order.

  LookupRecord* = tuple[seqIndex: uint16, lookupIndex: uint16]
    ## Nested lookup applied at a match position.

  ContextRule* = object
    ## Sequence context rule.
    input*: seq[uint32]
    ## Input glyphs after the first.
    records*: seq[LookupRecord]
    ## Nested lookups.

  ChainRule* = object
    ## Chained context rule.
    backtrack*: seq[uint32]
    ## Backtrack glyphs, nearest first.
    input*: seq[uint32]
    ## Input glyphs after the first.
    lookahead*: seq[uint32]
    ## Lookahead glyphs.
    records*: seq[LookupRecord]
    ## Nested lookups.

  ContextSubst* = object
    ## Sequence context substitution.
    format*: uint16
    ## Table format 1 to 6.
    coverage*: Coverage
    ## First glyph coverage.
    classDef*: ClassDef
    ## Input class definition for format 2 and 5.
    ruleSets*: seq[seq[ContextRule]]
    ## Rule sets per coverage index or class.
    coverages*: seq[Coverage]
    ## Per position coverages for format 3 and 6.
    records*: seq[LookupRecord]
    ## Nested lookups for format 3 and 6.

  ChainContextSubst* = object
    ## Chained context substitution.
    format*: uint16
    ## Table format 1 to 6.
    coverage*: Coverage
    ## First glyph coverage.
    backtrackClassDef*: ClassDef
    ## Backtrack class definition.
    inputClassDef*: ClassDef
    ## Input class definition.
    lookaheadClassDef*: ClassDef
    ## Lookahead class definition.
    ruleSets*: seq[seq[ChainRule]]
    ## Rule sets per coverage index or class.
    backtrackCoverages*: seq[Coverage]
    ## Per position backtrack coverages.
    inputCoverages*: seq[Coverage]
    ## Per position input coverages.
    lookaheadCoverages*: seq[Coverage]
    ## Per position lookahead coverages.
    records*: seq[LookupRecord]
    ## Nested lookups for format 3.

  ReverseChainSubst* = object
    ## Reverse chaining single substitution.
    coverage*: Coverage
    ## Current glyph coverage.
    backtrackCoverages*: seq[Coverage]
    ## Per position backtrack coverages.
    lookaheadCoverages*: seq[Coverage]
    ## Per position lookahead coverages.
    substitutes*: seq[uint32]
    ## Substitute per coverage index.

  Lookup* = object
    ## One lookup with flattened extension subtables.
    lookupType*: uint16
    ## OpenType lookup type.
    lookupFlag*: uint16
    ## Lookup flags.
    markFilteringSet*: uint16
    ## Mark filtering set index.
    isReverse*: bool
    ## True for reverse chaining lookups.
    singleSubsts*: seq[SingleSubst]
    ## Single substitution subtables.
    multipleSubsts*: seq[MultipleSubst]
    ## Multiple substitution subtables.
    alternateSubsts*: seq[AlternateSubst]
    ## Alternate substitution subtables.
    ligatureSubsts*: seq[LigatureSubst]
    ## Ligature substitution subtables.
    contextSubsts*: seq[ContextSubst]
    ## Context substitution subtables.
    chainSubsts*: seq[ChainContextSubst]
    ## Chained context subtables.
    reverseSubsts*: seq[ReverseChainSubst]
    ## Reverse chaining subtables.
    order*: seq[LookupEntry]
    ## Subtables in application order.

  ParsedLookup = object
    # A lookup parsed on first use, with its first-glyph filter.
    lookup: Lookup
    filter: InputFilter

  GsubTable = object
    scripts: seq[tuple[tag: uint32, script: ScriptTable]]
    features: seq[tuple[tag: uint32, lookups: seq[uint16]]]
    lookups: seq[Lookup]
    font: SfntFont
    lookupBase: int
    offsets: seq[int]
    parsed: seq[OnceCell[ParsedLookup]]

  GsubData* = object
    ## Parsed GSUB table. Copies are O(1) and share the parsed data through
    ## an atomically counted `Box`, so every shape through one ShaperFont,
    ## on any thread, uses the same lookups. A table parsed from a font
    ## defers lookup bodies until first use and publishes each one once;
    ## read them through `gsubLookup`. A default `GsubData` holds no table
    ## (`isNil`).
    data: Box[GsubTable]

const TagGsub = 0x47535542u32

template table(g: GsubData): lent GsubTable =
  g.data.unsafeGet()

proc initGsubData*(
    scripts: seq[tuple[tag: uint32, script: ScriptTable]] = @[],
    features: seq[tuple[tag: uint32, lookups: seq[uint16]]] = @[],
    lookups: seq[Lookup] = @[],
): GsubData =
  ## Builds a table from parsed parts. Every lookup is used as given.
  GsubData(
    data: box(GsubTable(scripts: scripts, features: features, lookups: lookups))
  )

proc isNil*(g: GsubData): bool {.inline.} =
  ## True for a default `GsubData` that holds no table.
  g.data.isEmpty

proc `==`*(a, b: GsubData): bool {.inline.} =
  ## True when both handles share one parsed table.
  sameBox(a.data, b.data)

proc scripts*(g: GsubData): lent seq[tuple[tag: uint32, script: ScriptTable]] {.inline.} =
  ## Script records.
  g.table.scripts

proc features*(g: GsubData): lent seq[tuple[tag: uint32, lookups: seq[uint16]]] {.inline.} =
  ## Features with lookup indices.
  g.table.features

proc lookups*(g: GsubData): lent seq[Lookup] {.inline.} =
  ## Lookups of a table built by `parseGsubTable` or `initGsubData`. Empty
  ## for a table parsed from a font: use `gsubLookup`.
  g.table.lookups

proc font*(g: GsubData): lent SfntFont {.inline.} =
  ## Font whose bytes hold deferred lookup bodies.
  g.table.font

proc lookupBase*(g: GsubData): int {.inline.} =
  ## Lookup list base offset.
  g.table.lookupBase

proc offsets*(g: GsubData): lent seq[int] {.inline.} =
  ## Per lookup table offsets of a table parsed from a font.
  g.table.offsets

iterator entries*(lookup: Lookup): LookupEntry =
  ## Order entries whose subtable exists. Parsed lookups always match;
  ## a lookup built by hand can name a missing subtable, which is skipped.
  for e in lookup.order:
    let n =
      case e.kind
      of lkSingle: lookup.singleSubsts.len
      of lkMultiple: lookup.multipleSubsts.len
      of lkAlternate: lookup.alternateSubsts.len
      of lkLigature: lookup.ligatureSubsts.len
      of lkContext: lookup.contextSubsts.len
      of lkChain: lookup.chainSubsts.len
      of lkReverse: lookup.reverseSubsts.len
      of lkOther: 0
    if e.kind == lkOther or (e.index >= 0 and e.index < n):
      yield e

iterator firstCoverages*(lookup: Lookup): lent Coverage =
  ## Coverages that can start a match, in subtable order.
  for e in lookup.entries:
    case e.kind
    of lkSingle: yield lookup.singleSubsts[e.index].coverage
    of lkMultiple: yield lookup.multipleSubsts[e.index].coverage
    of lkAlternate: yield lookup.alternateSubsts[e.index].coverage
    of lkLigature: yield lookup.ligatureSubsts[e.index].coverage
    of lkContext:
      template sub: untyped = lookup.contextSubsts[e.index]
      if sub.format in [1'u16, 2'u16, 4'u16, 5'u16]:
        yield sub.coverage
      elif sub.format in [3'u16, 6'u16]:
        if sub.coverages.len > 0: yield sub.coverages[0]
    of lkChain:
      template sub: untyped = lookup.chainSubsts[e.index]
      if sub.format in [1'u16, 2'u16, 4'u16, 5'u16]:
        yield sub.coverage
      elif sub.format == 3'u16:
        if sub.inputCoverages.len > 0: yield sub.inputCoverages[0]
    of lkReverse: yield lookup.reverseSubsts[e.index].coverage
    of lkOther: discard

proc parseLangSys*(bytes: openArray[uint8], off: int): LangSys =
  ## Parses one language system record.
  if off + 6 > bytes.len:
    raise newException(FontError, "short LangSys table")
  let featureCount = int(readU16(bytes, off + 4))
  if off + 6 + featureCount * 2 > bytes.len:
    raise newException(FontError, "short LangSys table")
  var indices = newSeq[uint16](featureCount)
  for i in 0 ..< featureCount:
    indices[i] = readU16(bytes, off + 6 + i * 2)
  LangSys(requiredFeature: readU16(bytes, off + 2), featureIndices: indices)

proc parseScriptTable*(bytes: openArray[uint8], off: int): ScriptTable =
  ## Parses one script table.
  if off + 4 > bytes.len:
    raise newException(FontError, "short Script table")
  let defaultOff = int(readU16(bytes, off))
  let langCount = int(readU16(bytes, off + 2))
  if off + 4 + langCount * 6 > bytes.len:
    raise newException(FontError, "short Script table")
  var defaultLang: Option[LangSys] = none(LangSys)
  if defaultOff != 0:
    defaultLang = some(parseLangSys(bytes, off + defaultOff))
  var langs: seq[tuple[tag: uint32, lang: LangSys]] = @[]
  for i in 0 ..< langCount:
    let base = off + 4 + i * 6
    let tag = readU32(bytes, base)
    let langOff = int(readU16(bytes, base + 4))
    langs.add((tag, parseLangSys(bytes, off + langOff)))
  ScriptTable(defaultLang: defaultLang, langSys: langs)

proc parseScriptList*(bytes: openArray[uint8],
    off: int): seq[tuple[tag: uint32, script: ScriptTable]] =
  ## Parses the script list.
  if off + 2 > bytes.len:
    raise newException(FontError, "short ScriptList")
  let scriptCount = int(readU16(bytes, off))
  if off + 2 + scriptCount * 6 > bytes.len:
    raise newException(FontError, "short ScriptList")
  result = @[]
  for i in 0 ..< scriptCount:
    let base = off + 2 + i * 6
    result.add((readU32(bytes, base),
      parseScriptTable(bytes, off + int(readU16(bytes, base + 4)))))

proc parseFeatureList*(bytes: openArray[uint8],
    off: int): seq[tuple[tag: uint32, lookups: seq[uint16]]] =
  ## Parses the feature list.
  if off + 2 > bytes.len:
    raise newException(FontError, "short FeatureList")
  let featureCount = int(readU16(bytes, off))
  if off + 2 + featureCount * 6 > bytes.len:
    raise newException(FontError, "short FeatureList")
  result = @[]
  for i in 0 ..< featureCount:
    let base = off + 2 + i * 6
    let fbase = off + int(readU16(bytes, base + 4))
    if fbase + 4 > bytes.len:
      raise newException(FontError, "short Feature table")
    let lookupCount = int(readU16(bytes, fbase + 2))
    if fbase + 4 + lookupCount * 2 > bytes.len:
      raise newException(FontError, "short Feature table")
    var lookups = newSeq[uint16](lookupCount)
    for j in 0 ..< lookupCount:
      lookups[j] = readU16(bytes, fbase + 4 + j * 2)
    result.add((readU32(bytes, base), lookups))

proc parseSingleSubst*(bytes: openArray[uint8], off: int): SingleSubst =
  ## Parses formats 1 and 2 plus wide 3 and 4.
  if off + 4 > bytes.len:
    raise newException(FontError, "short SingleSubst table")
  let format = readU16(bytes, off)
  if format == 1u16:
    let covOff = int(readU16(bytes, off + 2))
    let coverage = parseCoverage(bytes, off + covOff)
    if off + 6 > bytes.len:
      raise newException(FontError, "short SingleSubst format 1")
    SingleSubst(coverage: coverage, wide: false, kind: ssDelta,
      delta: int32(readI16(bytes, off + 4)))
  elif format == 2u16:
    let covOff = int(readU16(bytes, off + 2))
    let coverage = parseCoverage(bytes, off + covOff)
    if off + 6 > bytes.len:
      raise newException(FontError, "short SingleSubst format 2")
    let count = int(readU16(bytes, off + 4))
    if off + 6 + count * 2 > bytes.len:
      raise newException(FontError, "short SingleSubst format 2")
    var subs = newSeq[uint32](count)
    for i in 0 ..< count:
      subs[i] = uint32(readU16(bytes, off + 6 + i * 2))
    SingleSubst(coverage: coverage, wide: false, kind: ssArray,
      substitutes: subs)
  elif format == 3u16:
    if off + 9 > bytes.len:
      raise newException(FontError, "short SingleSubst format 3")
    let covOff = readOffset32(bytes, off + 2)
    let coverage =
      if covOff == 0: noCoverage()
      else: parseCoverage(bytes, off + covOff)
    SingleSubst(coverage: coverage, wide: true, kind: ssDelta,
      delta: readI24(bytes, off + 6))
  elif format == 4u16:
    if off + 9 > bytes.len:
      raise newException(FontError, "short SingleSubst format 4")
    let covOff = readOffset32(bytes, off + 2)
    let coverage =
      if covOff == 0: noCoverage()
      else: parseCoverage(bytes, off + covOff)
    let count = int(readU24(bytes, off + 6))
    if off + 9 + count * 3 > bytes.len:
      raise newException(FontError, "short SingleSubst format 4")
    var subs = newSeq[uint32](count)
    for i in 0 ..< count:
      subs[i] = readU24(bytes, off + 9 + i * 3)
    SingleSubst(coverage: coverage, wide: true, kind: ssArray,
      substitutes: subs)
  else:
    raise newException(FontError, "unsupported SingleSubst format")

proc parseMultipleSubst(bytes: openArray[uint8], off: int): MultipleSubst =
  # Parses a multiple substitution subtable.
  if off + 4 > bytes.len:
    raise newException(FontError, "short MultipleSubst table")
  let format = readU16(bytes, off)
  if format == 1u16:
    let covOff = int(readU16(bytes, off + 2))
    let coverage = parseCoverage(bytes, off + covOff)
    let count = int(readU16(bytes, off + 4))
    if off + 6 + count * 2 > bytes.len:
      raise newException(FontError, "short MultipleSubst table")
    var seqs: seq[seq[uint32]] = @[]
    for i in 0 ..< count:
      let soff = off + int(readU16(bytes, off + 6 + i * 2))
      if soff + 2 > bytes.len:
        raise newException(FontError, "short Sequence table")
      let n = int(readU16(bytes, soff))
      if soff + 2 + n * 2 > bytes.len:
        raise newException(FontError, "short Sequence table")
      var s = newSeq[uint32](n)
      for j in 0 ..< n:
        s[j] = uint32(readU16(bytes, soff + 2 + j * 2))
      seqs.add(s)
    MultipleSubst(coverage: coverage, sequences: seqs)
  elif format == 2u16:
    if off + 9 > bytes.len:
      raise newException(FontError, "short MultipleSubst format 2")
    let covOff = readOffset32(bytes, off + 2)
    let coverage =
      if covOff == 0: noCoverage()
      else: parseCoverage(bytes, off + covOff)
    let count = int(readU24(bytes, off + 6))
    if off + 9 + count * 3 > bytes.len:
      raise newException(FontError, "short MultipleSubst format 2")
    var seqs: seq[seq[uint32]] = @[]
    for i in 0 ..< count:
      let soff = off + readOffset24(bytes, off + 9 + i * 3)
      if soff + 2 > bytes.len:
        raise newException(FontError, "short Sequence table")
      let n = int(readU16(bytes, soff))
      if soff + 2 + n * 3 > bytes.len:
        raise newException(FontError, "short Sequence table")
      var s = newSeq[uint32](n)
      for j in 0 ..< n:
        s[j] = readU24(bytes, soff + 2 + j * 3)
      seqs.add(s)
    MultipleSubst(coverage: coverage, sequences: seqs)
  else:
    raise newException(FontError, "unsupported MultipleSubst format")

proc parseLigatureSubst(bytes: openArray[uint8], off: int): LigatureSubst =
  # Parses a ligature substitution subtable.
  if off + 4 > bytes.len:
    raise newException(FontError, "short LigatureSubst table")
  let format = readU16(bytes, off)
  if format == 1u16:
    let covOff = int(readU16(bytes, off + 2))
    let coverage = parseCoverage(bytes, off + covOff)
    let count = int(readU16(bytes, off + 4))
    if off + 6 + count * 2 > bytes.len:
      raise newException(FontError, "short LigatureSubst table")
    var sets: seq[seq[Ligature]] = @[]
    for i in 0 ..< count:
      let setOff = off + int(readU16(bytes, off + 6 + i * 2))
      if setOff + 2 > bytes.len:
        raise newException(FontError, "short LigatureSet table")
      let ligCount = int(readU16(bytes, setOff))
      if setOff + 2 + ligCount * 2 > bytes.len:
        raise newException(FontError, "short LigatureSet table")
      var ligs: seq[Ligature] = @[]
      for j in 0 ..< ligCount:
        let loff = setOff + int(readU16(bytes, setOff + 2 + j * 2))
        if loff + 4 > bytes.len:
          raise newException(FontError, "short Ligature table")
        let ligGlyph = uint32(readU16(bytes, loff))
        let compCount = int(readU16(bytes, loff + 2))
        if compCount < 1 or loff + 4 + (compCount - 1) * 2 > bytes.len:
          raise newException(FontError, "short Ligature table")
        var comps = newSeq[uint32](compCount - 1)
        for k in 0 ..< compCount - 1:
          comps[k] = uint32(readU16(bytes, loff + 4 + k * 2))
        ligs.add(Ligature(ligGlyph: ligGlyph, components: comps))
      sets.add(ligs)
    LigatureSubst(coverage: coverage, sets: sets)
  elif format == 2u16:
    if off + 9 > bytes.len:
      raise newException(FontError, "short LigatureSubst format 2")
    let covOff = readOffset32(bytes, off + 2)
    let coverage =
      if covOff == 0: noCoverage()
      else: parseCoverage(bytes, off + covOff)
    let count = int(readU24(bytes, off + 6))
    if off + 9 + count * 3 > bytes.len:
      raise newException(FontError, "short LigatureSubst format 2")
    var sets: seq[seq[Ligature]] = @[]
    for i in 0 ..< count:
      let setOff = off + readOffset24(bytes, off + 9 + i * 3)
      if setOff + 2 > bytes.len:
        raise newException(FontError, "short LigatureSet table")
      let ligCount = int(readU16(bytes, setOff))
      if setOff + 2 + ligCount * 3 > bytes.len:
        raise newException(FontError, "short LigatureSet table")
      var ligs: seq[Ligature] = @[]
      for j in 0 ..< ligCount:
        let loff = setOff + readOffset24(bytes, setOff + 2 + j * 3)
        if loff + 5 > bytes.len:
          raise newException(FontError, "short Ligature table")
        let ligGlyph = readU24(bytes, loff)
        let compCount = int(readU16(bytes, loff + 3))
        if compCount < 1 or loff + 5 + (compCount - 1) * 3 > bytes.len:
          raise newException(FontError, "short Ligature table")
        var comps = newSeq[uint32](compCount - 1)
        for k in 0 ..< compCount - 1:
          comps[k] = readU24(bytes, loff + 5 + k * 3)
        ligs.add(Ligature(ligGlyph: ligGlyph, components: comps))
      sets.add(ligs)
    LigatureSubst(coverage: coverage, sets: sets)
  else:
    raise newException(FontError, "unsupported LigatureSubst format")

proc parseAlternateSubst(bytes: openArray[uint8], off: int): AlternateSubst =
  # Parses an alternate substitution subtable.
  if off + 4 > bytes.len:
    raise newException(FontError, "short AlternateSubst table")
  let format = readU16(bytes, off)
  if format == 1u16:
    let covOff = int(readU16(bytes, off + 2))
    let coverage = parseCoverage(bytes, off + covOff)
    let count = int(readU16(bytes, off + 4))
    if off + 6 + count * 2 > bytes.len:
      raise newException(FontError, "short AlternateSubst table")
    var sets: seq[seq[uint32]] = @[]
    for i in 0 ..< count:
      let soff = off + int(readU16(bytes, off + 6 + i * 2))
      if soff + 2 > bytes.len:
        raise newException(FontError, "short AlternateSet table")
      let n = int(readU16(bytes, soff))
      if soff + 2 + n * 2 > bytes.len:
        raise newException(FontError, "short AlternateSet table")
      var s = newSeq[uint32](n)
      for j in 0 ..< n:
        s[j] = uint32(readU16(bytes, soff + 2 + j * 2))
      sets.add(s)
    AlternateSubst(coverage: coverage, sets: sets)
  elif format == 2u16:
    if off + 9 > bytes.len:
      raise newException(FontError, "short AlternateSubst format 2")
    let covOff = readOffset32(bytes, off + 2)
    let coverage =
      if covOff == 0: noCoverage()
      else: parseCoverage(bytes, off + covOff)
    let count = int(readU24(bytes, off + 6))
    if off + 9 + count * 3 > bytes.len:
      raise newException(FontError, "short AlternateSubst format 2")
    var sets: seq[seq[uint32]] = @[]
    for i in 0 ..< count:
      let soff = off + readOffset24(bytes, off + 9 + i * 3)
      if soff + 2 > bytes.len:
        raise newException(FontError, "short AlternateSet table")
      let n = int(readU16(bytes, soff))
      if soff + 2 + n * 3 > bytes.len:
        raise newException(FontError, "short AlternateSet table")
      var s = newSeq[uint32](n)
      for j in 0 ..< n:
        s[j] = readU24(bytes, soff + 2 + j * 3)
      sets.add(s)
    AlternateSubst(coverage: coverage, sets: sets)
  else:
    raise newException(FontError, "unsupported AlternateSubst format")

proc parseLookupRecords(bytes: openArray[uint8], off: int,
    count: int): seq[LookupRecord] =
  # Parses nested lookup records.
  if off < 0 or off + count * 4 > bytes.len:
    raise newException(FontError, "short SubstLookupRecord table")
  result = newSeq[LookupRecord](count)
  for i in 0 ..< count:
    result[i] = (readU16(bytes, off + i * 4), readU16(bytes, off + i * 4 + 2))

proc parseSeqValues(bytes: openArray[uint8], off: int,
    count: int): seq[uint32] =
  # Parses a glyph id sequence.
  if off < 0 or off + count * 2 > bytes.len:
    raise newException(FontError, "short sequence rule table")
  result = newSeq[uint32](count)
  for i in 0 ..< count:
    result[i] = uint32(readU16(bytes, off + i * 2))

proc parseSeqValues24(bytes: openArray[uint8], off: int,
    count: int): seq[uint32] =
  # Parses a 24 bit glyph id sequence.
  if off < 0 or off + count * 3 > bytes.len:
    raise newException(FontError, "short sequence rule table")
  result = newSeq[uint32](count)
  for i in 0 ..< count:
    result[i] = readU24(bytes, off + i * 3)

proc parseContextRule(bytes: openArray[uint8], off: int): ContextRule =
  # Parses one sequence rule.
  if off + 4 > bytes.len:
    raise newException(FontError, "short SequenceRule table")
  let glyphCount = int(readU16(bytes, off))
  let substCount = int(readU16(bytes, off + 2))
  let inputCount = max(0, glyphCount - 1)
  let inputEnd = off + 4 + inputCount * 2
  if inputEnd + substCount * 4 > bytes.len:
    raise newException(FontError, "short SequenceRule table")
  ContextRule(input: parseSeqValues(bytes, off + 4, inputCount),
    records: parseLookupRecords(bytes, inputEnd, substCount))

proc parseContextRuleWide(bytes: openArray[uint8], off: int): ContextRule =
  # Parses one wide sequence rule.
  if off + 4 > bytes.len:
    raise newException(FontError, "short SequenceRule table")
  let glyphCount = int(readU16(bytes, off))
  let substCount = int(readU16(bytes, off + 2))
  let inputCount = max(0, glyphCount - 1)
  let inputEnd = off + 4 + inputCount * 3
  if inputEnd + substCount * 4 > bytes.len:
    raise newException(FontError, "short SequenceRule table")
  ContextRule(input: parseSeqValues24(bytes, off + 4, inputCount),
    records: parseLookupRecords(bytes, inputEnd, substCount))

proc parseChainRule(bytes: openArray[uint8], off: int): ChainRule =
  # Parses one chained rule.
  if off + 2 > bytes.len:
    raise newException(FontError, "short ChainedSequenceRule table")
  let backCount = int(readU16(bytes, off))
  let backEnd = off + 2 + backCount * 2
  if backEnd + 2 > bytes.len:
    raise newException(FontError, "short ChainedSequenceRule table")
  let inputCount = int(readU16(bytes, backEnd))
  let inputVals = max(0, inputCount - 1)
  let inputEnd = backEnd + 2 + inputVals * 2
  if inputEnd + 2 > bytes.len:
    raise newException(FontError, "short ChainedSequenceRule table")
  let lookCount = int(readU16(bytes, inputEnd))
  let lookEnd = inputEnd + 2 + lookCount * 2
  if lookEnd + 2 > bytes.len:
    raise newException(FontError, "short ChainedSequenceRule table")
  let substCount = int(readU16(bytes, lookEnd))
  if lookEnd + 2 + substCount * 4 > bytes.len:
    raise newException(FontError, "short ChainedSequenceRule table")
  ChainRule(backtrack: parseSeqValues(bytes, off + 2, backCount),
    input: parseSeqValues(bytes, backEnd + 2, inputVals),
    lookahead: parseSeqValues(bytes, inputEnd + 2, lookCount),
    records: parseLookupRecords(bytes, lookEnd + 2, substCount))

proc parseChainRuleWide(bytes: openArray[uint8], off: int): ChainRule =
  # Parses one wide chained rule.
  if off + 2 > bytes.len:
    raise newException(FontError, "short ChainedSequenceRule table")
  let backCount = int(readU16(bytes, off))
  let backEnd = off + 2 + backCount * 3
  if backEnd + 2 > bytes.len:
    raise newException(FontError, "short ChainedSequenceRule table")
  let inputCount = int(readU16(bytes, backEnd))
  let inputVals = max(0, inputCount - 1)
  let inputEnd = backEnd + 2 + inputVals * 3
  if inputEnd + 2 > bytes.len:
    raise newException(FontError, "short ChainedSequenceRule table")
  let lookCount = int(readU16(bytes, inputEnd))
  let lookEnd = inputEnd + 2 + lookCount * 3
  if lookEnd + 2 > bytes.len:
    raise newException(FontError, "short ChainedSequenceRule table")
  let substCount = int(readU16(bytes, lookEnd))
  if lookEnd + 2 + substCount * 4 > bytes.len:
    raise newException(FontError, "short ChainedSequenceRule table")
  ChainRule(backtrack: parseSeqValues24(bytes, off + 2, backCount),
    input: parseSeqValues24(bytes, backEnd + 2, inputVals),
    lookahead: parseSeqValues24(bytes, inputEnd + 2, lookCount),
    records: parseLookupRecords(bytes, lookEnd + 2, substCount))

proc parseContextRuleSet(bytes: openArray[uint8],
    setOff: int): seq[ContextRule] =
  # Parses one sequence rule set.
  if setOff + 2 > bytes.len:
    raise newException(FontError, "short SequenceRuleSet table")
  let ruleCount = int(readU16(bytes, setOff))
  if setOff + 2 + ruleCount * 2 > bytes.len:
    raise newException(FontError, "short SequenceRuleSet table")
  result = @[]
  for i in 0 ..< ruleCount:
    let roff = int(readU16(bytes, setOff + 2 + i * 2))
    if roff == 0:
      continue
    result.add(parseContextRule(bytes, setOff + roff))

proc parseContextRuleSetClassWide(bytes: openArray[uint8],
    setOff: int): seq[ContextRule] =
  # Parses one wide class rule set.
  ## 24-bit rule offsets with 16-bit class values (Sequence/Chained
  ## Format5 inner for class rules).
  if setOff + 2 > bytes.len:
    raise newException(FontError, "short SequenceRuleSet table")
  let ruleCount = int(readU16(bytes, setOff))
  if setOff + 2 + ruleCount * 3 > bytes.len:
    raise newException(FontError, "short SequenceRuleSet table")
  result = @[]
  for i in 0 ..< ruleCount:
    let roff = readOffset24(bytes, setOff + 2 + i * 3)
    if roff == 0:
      continue
    result.add(parseContextRule(bytes, setOff + roff))

proc parseContextRuleSetNarrowWide(bytes: openArray[uint8],
    setOff: int): seq[ContextRule] =
  # Parses one narrow wide rule set.
  ## Outer 24-bit offsets but inner 16-bit rule offsets with 24-bit
  ## values (Sequence Format4).
  if setOff + 2 > bytes.len:
    raise newException(FontError, "short SequenceRuleSet table")
  let ruleCount = int(readU16(bytes, setOff))
  if setOff + 2 + ruleCount * 2 > bytes.len:
    raise newException(FontError, "short SequenceRuleSet table")
  result = @[]
  for i in 0 ..< ruleCount:
    let roff = int(readU16(bytes, setOff + 2 + i * 2))
    if roff == 0:
      continue
    result.add(parseContextRuleWide(bytes, setOff + roff))

proc parseChainRuleSet(bytes: openArray[uint8], setOff: int): seq[ChainRule] =
  # Parses one chained rule set.
  if setOff + 2 > bytes.len:
    raise newException(FontError, "short ChainedSequenceRuleSet table")
  let ruleCount = int(readU16(bytes, setOff))
  if setOff + 2 + ruleCount * 2 > bytes.len:
    raise newException(FontError, "short ChainedSequenceRuleSet table")
  result = @[]
  for i in 0 ..< ruleCount:
    let roff = int(readU16(bytes, setOff + 2 + i * 2))
    if roff == 0:
      continue
    result.add(parseChainRule(bytes, setOff + roff))

proc parseChainRuleSetWide(bytes: openArray[uint8],
    setOff: int): seq[ChainRule] =
  # Parses one wide chained rule set.
  ## 24-bit rule offsets with 24-bit values (Chained Format4/5).
  if setOff + 2 > bytes.len:
    raise newException(FontError, "short ChainedSequenceRuleSet table")
  let ruleCount = int(readU16(bytes, setOff))
  if setOff + 2 + ruleCount * 3 > bytes.len:
    raise newException(FontError, "short ChainedSequenceRuleSet table")
  result = @[]
  for i in 0 ..< ruleCount:
    let roff = readOffset24(bytes, setOff + 2 + i * 3)
    if roff == 0:
      continue
    result.add(parseChainRuleWide(bytes, setOff + roff))

proc parseChainRuleSetClassWide(bytes: openArray[uint8],
    setOff: int): seq[ChainRule] =
  # Parses one wide class chained rule set.
  ## 24-bit rule offsets with 16-bit class values (Chained Format5
  ## inner for class rules).
  if setOff + 2 > bytes.len:
    raise newException(FontError, "short ChainedSequenceRuleSet table")
  let ruleCount = int(readU16(bytes, setOff))
  if setOff + 2 + ruleCount * 3 > bytes.len:
    raise newException(FontError, "short ChainedSequenceRuleSet table")
  result = @[]
  for i in 0 ..< ruleCount:
    let roff = readOffset24(bytes, setOff + 2 + i * 3)
    if roff == 0:
      continue
    result.add(parseChainRule(bytes, setOff + roff))

proc parseCoverageList(bytes: openArray[uint8], base: int, off: int,
    count: int): seq[Coverage] =
  # Parses a coverage list.
  if off < 0 or off + count * 2 > bytes.len:
    raise newException(FontError, "short coverage list")
  result = newSeq[Coverage](count)
  for i in 0 ..< count:
    let coff = int(readU16(bytes, off + i * 2))
    if coff == 0:
      result[i] = noCoverage()
    else:
      result[i] = parseCoverage(bytes, base + coff)

proc parseCoverageList24(bytes: openArray[uint8], base: int, off: int,
    count: int): seq[Coverage] =
  # Parses a 24 bit coverage list.
  if off < 0 or off + count * 3 > bytes.len:
    raise newException(FontError, "short coverage list")
  result = newSeq[Coverage](count)
  for i in 0 ..< count:
    let coff = readOffset24(bytes, off + i * 3)
    if coff == 0:
      result[i] = noCoverage()
    else:
      result[i] = parseCoverage(bytes, base + coff)

proc parseContextSubst*(bytes: openArray[uint8], off: int): ContextSubst =
  ## Parses sequence context formats 1 to 6.
  if off + 6 > bytes.len:
    raise newException(FontError, "short SequenceContext table")
  let format = readU16(bytes, off)
  if format == 1u16:
    let covOff = int(readU16(bytes, off + 2))
    let coverage =
      if covOff == 0: noCoverage()
      else: parseCoverage(bytes, off + covOff)
    let setCount = int(readU16(bytes, off + 4))
    if off + 6 + setCount * 2 > bytes.len:
      raise newException(FontError, "short SequenceContextFormat1 table")
    var sets: seq[seq[ContextRule]] = @[]
    for i in 0 ..< setCount:
      let soff = int(readU16(bytes, off + 6 + i * 2))
      if soff == 0:
        sets.add(@[])
      else:
        sets.add(parseContextRuleSet(bytes, off + soff))
    ContextSubst(format: 1u16, coverage: coverage,
      classDef: noClassDef(), ruleSets: sets, coverages: @[], records: @[])
  elif format == 2u16:
    if off + 8 > bytes.len:
      raise newException(FontError, "short SequenceContextFormat2 table")
    let covOff = int(readU16(bytes, off + 2))
    let coverage =
      if covOff == 0: noCoverage()
      else: parseCoverage(bytes, off + covOff)
    let classOff = int(readU16(bytes, off + 4))
    let classDef =
      if classOff == 0: noClassDef()
      else: parseClassDef(bytes, off + classOff)
    let setCount = int(readU16(bytes, off + 6))
    if off + 8 + setCount * 2 > bytes.len:
      raise newException(FontError, "short SequenceContextFormat2 table")
    var sets: seq[seq[ContextRule]] = @[]
    for i in 0 ..< setCount:
      let soff = int(readU16(bytes, off + 8 + i * 2))
      if soff == 0:
        sets.add(@[])
      else:
        sets.add(parseContextRuleSet(bytes, off + soff))
    ContextSubst(format: 2u16, coverage: coverage, classDef: classDef,
      ruleSets: sets, coverages: @[], records: @[])
  elif format == 3u16:
    let glyphCount = int(readU16(bytes, off + 2))
    let substCount = int(readU16(bytes, off + 4))
    if off + 6 + glyphCount * 2 + substCount * 4 > bytes.len:
      raise newException(FontError, "short SequenceContextFormat3 table")
    let covs = parseCoverageList(bytes, off, off + 6, glyphCount)
    let recs = parseLookupRecords(bytes, off + 6 + glyphCount * 2, substCount)
    ContextSubst(format: 3u16, coverage: noCoverage(),
      classDef: noClassDef(), ruleSets: @[], coverages: covs, records: recs)
  elif format == 4u16:
    if off + 9 > bytes.len:
      raise newException(FontError, "short SequenceContextFormat4 table")
    let covOff = readOffset32(bytes, off + 2)
    let coverage =
      if covOff == 0: noCoverage()
      else: parseCoverage(bytes, off + covOff)
    let setCount = int(readU24(bytes, off + 6))
    if off + 9 + setCount * 3 > bytes.len:
      raise newException(FontError, "short SequenceContextFormat4 table")
    var sets: seq[seq[ContextRule]] = @[]
    for i in 0 ..< setCount:
      let soff = readOffset24(bytes, off + 9 + i * 3)
      if soff == 0:
        sets.add(@[])
      else:
        sets.add(parseContextRuleSetNarrowWide(bytes, off + soff))
    ContextSubst(format: 4u16, coverage: coverage,
      classDef: noClassDef(), ruleSets: sets, coverages: @[], records: @[])
  elif format == 5u16:
    if off + 13 > bytes.len:
      raise newException(FontError, "short SequenceContextFormat5 table")
    let covOff = readOffset32(bytes, off + 2)
    let coverage =
      if covOff == 0: noCoverage()
      else: parseCoverage(bytes, off + covOff)
    let classOff = readOffset32(bytes, off + 6)
    let classDef =
      if classOff == 0: noClassDef()
      else: parseClassDef(bytes, off + classOff)
    let setCount = int(readU24(bytes, off + 10))
    if off + 13 + setCount * 3 > bytes.len:
      raise newException(FontError, "short SequenceContextFormat5 table")
    var sets: seq[seq[ContextRule]] = @[]
    for i in 0 ..< setCount:
      let soff = readOffset24(bytes, off + 13 + i * 3)
      if soff == 0:
        sets.add(@[])
      else:
        sets.add(parseContextRuleSetClassWide(bytes, off + soff))
    ContextSubst(format: 5u16, coverage: coverage, classDef: classDef,
      ruleSets: sets, coverages: @[], records: @[])
  elif format == 6u16:
    if off + 6 > bytes.len:
      raise newException(FontError, "short SequenceContextFormat6 table")
    let glyphCount = int(readU16(bytes, off + 2))
    let substCount = int(readU16(bytes, off + 4))
    if off + 6 + glyphCount * 3 + substCount * 4 > bytes.len:
      raise newException(FontError, "short SequenceContextFormat6 table")
    let covs = parseCoverageList24(bytes, off, off + 6, glyphCount)
    let recs = parseLookupRecords(bytes, off + 6 + glyphCount * 3,
      substCount)
    ContextSubst(format: 6u16, coverage: noCoverage(),
      classDef: noClassDef(), ruleSets: @[], coverages: covs, records: recs)
  else:
    raise newException(FontError, "unsupported SequenceContext format")

proc parseChainContextSubst*(bytes: openArray[uint8],
    off: int): ChainContextSubst =
  ## Parses chained context formats 1 to 6.
  if off + 6 > bytes.len:
    raise newException(FontError, "short ChainedSequenceContext table")
  let format = readU16(bytes, off)
  if format == 1u16:
    let covOff = int(readU16(bytes, off + 2))
    let coverage =
      if covOff == 0: noCoverage()
      else: parseCoverage(bytes, off + covOff)
    let setCount = int(readU16(bytes, off + 4))
    if off + 6 + setCount * 2 > bytes.len:
      raise newException(FontError, "short ChainedSequenceContextFormat1")
    var sets: seq[seq[ChainRule]] = @[]
    for i in 0 ..< setCount:
      let soff = int(readU16(bytes, off + 6 + i * 2))
      if soff == 0:
        sets.add(@[])
      else:
        sets.add(parseChainRuleSet(bytes, off + soff))
    ChainContextSubst(format: 1u16, coverage: coverage,
      backtrackClassDef: noClassDef(), inputClassDef: noClassDef(),
      lookaheadClassDef: noClassDef(), ruleSets: sets,
      backtrackCoverages: @[], inputCoverages: @[], lookaheadCoverages: @[],
      records: @[])
  elif format == 2u16:
    if off + 12 > bytes.len:
      raise newException(FontError, "short ChainedSequenceContextFormat2")
    let covOff = int(readU16(bytes, off + 2))
    let coverage =
      if covOff == 0: noCoverage()
      else: parseCoverage(bytes, off + covOff)
    let backOff = int(readU16(bytes, off + 4))
    let inputOff = int(readU16(bytes, off + 6))
    let lookOff = int(readU16(bytes, off + 8))
    let backDef =
      if backOff == 0: noClassDef()
      else: parseClassDef(bytes, off + backOff)
    let inputDef =
      if inputOff == 0: noClassDef()
      else: parseClassDef(bytes, off + inputOff)
    let lookDef =
      if lookOff == 0: noClassDef()
      else: parseClassDef(bytes, off + lookOff)
    let setCount = int(readU16(bytes, off + 10))
    if off + 12 + setCount * 2 > bytes.len:
      raise newException(FontError, "short ChainedSequenceContextFormat2")
    var sets: seq[seq[ChainRule]] = @[]
    for i in 0 ..< setCount:
      let soff = int(readU16(bytes, off + 12 + i * 2))
      if soff == 0:
        sets.add(@[])
      else:
        sets.add(parseChainRuleSet(bytes, off + soff))
    ChainContextSubst(format: 2u16, coverage: coverage,
      backtrackClassDef: backDef, inputClassDef: inputDef,
      lookaheadClassDef: lookDef, ruleSets: sets,
      backtrackCoverages: @[], inputCoverages: @[], lookaheadCoverages: @[],
      records: @[])
  elif format == 3u16:
    if off + 4 > bytes.len:
      raise newException(FontError, "short ChainedSequenceContextFormat3")
    let backCount = int(readU16(bytes, off + 2))
    var p = off + 4
    if p + backCount * 2 > bytes.len:
      raise newException(FontError, "short ChainedSequenceContextFormat3")
    let backCovs = parseCoverageList(bytes, off, p, backCount)
    p += backCount * 2
    if p + 2 > bytes.len:
      raise newException(FontError, "short ChainedSequenceContextFormat3")
    let inputCount = int(readU16(bytes, p))
    p += 2
    if p + inputCount * 2 > bytes.len:
      raise newException(FontError, "short ChainedSequenceContextFormat3")
    let inputCovs = parseCoverageList(bytes, off, p, inputCount)
    p += inputCount * 2
    if p + 2 > bytes.len:
      raise newException(FontError, "short ChainedSequenceContextFormat3")
    let lookCount = int(readU16(bytes, p))
    p += 2
    if p + lookCount * 2 > bytes.len:
      raise newException(FontError, "short ChainedSequenceContextFormat3")
    let lookCovs = parseCoverageList(bytes, off, p, lookCount)
    p += lookCount * 2
    if p + 2 > bytes.len:
      raise newException(FontError, "short ChainedSequenceContextFormat3")
    let substCount = int(readU16(bytes, p))
    p += 2
    if p + substCount * 4 > bytes.len:
      raise newException(FontError, "short ChainedSequenceContextFormat3")
    let recs = parseLookupRecords(bytes, p, substCount)
    ChainContextSubst(format: 3u16, coverage: noCoverage(),
      backtrackClassDef: noClassDef(), inputClassDef: noClassDef(),
      lookaheadClassDef: noClassDef(), ruleSets: @[],
      backtrackCoverages: backCovs, inputCoverages: inputCovs,
      lookaheadCoverages: lookCovs, records: recs)
  elif format == 4u16:
    if off + 9 > bytes.len:
      raise newException(FontError, "short ChainedSequenceContextFormat4")
    let covOff = readOffset32(bytes, off + 2)
    let coverage =
      if covOff == 0: noCoverage()
      else: parseCoverage(bytes, off + covOff)
    let setCount = int(readU24(bytes, off + 6))
    if off + 9 + setCount * 3 > bytes.len:
      raise newException(FontError, "short ChainedSequenceContextFormat4")
    var sets: seq[seq[ChainRule]] = @[]
    for i in 0 ..< setCount:
      let soff = readOffset24(bytes, off + 9 + i * 3)
      if soff == 0:
        sets.add(@[])
      else:
        sets.add(parseChainRuleSetWide(bytes, off + soff))
    ChainContextSubst(format: 4u16, coverage: coverage,
      backtrackClassDef: noClassDef(), inputClassDef: noClassDef(),
      lookaheadClassDef: noClassDef(), ruleSets: sets,
      backtrackCoverages: @[], inputCoverages: @[], lookaheadCoverages: @[],
      records: @[])
  elif format == 5u16:
    if off + 20 > bytes.len:
      raise newException(FontError, "short ChainedSequenceContextFormat5")
    let covOff = readOffset32(bytes, off + 2)
    let coverage =
      if covOff == 0: noCoverage()
      else: parseCoverage(bytes, off + covOff)
    let backOff = readOffset32(bytes, off + 6)
    let inputOff = readOffset32(bytes, off + 10)
    let lookOff = readOffset32(bytes, off + 14)
    let backDef =
      if backOff == 0: noClassDef()
      else: parseClassDef(bytes, off + backOff)
    let inputDef =
      if inputOff == 0: noClassDef()
      else: parseClassDef(bytes, off + inputOff)
    let lookDef =
      if lookOff == 0: noClassDef()
      else: parseClassDef(bytes, off + lookOff)
    let setCount = int(readU16(bytes, off + 18))
    if off + 20 + setCount * 3 > bytes.len:
      raise newException(FontError, "short ChainedSequenceContextFormat5")
    var sets: seq[seq[ChainRule]] = @[]
    for i in 0 ..< setCount:
      let soff = readOffset24(bytes, off + 20 + i * 3)
      if soff == 0:
        sets.add(@[])
      else:
        sets.add(parseChainRuleSetClassWide(bytes, off + soff))
    ChainContextSubst(format: 5u16, coverage: coverage,
      backtrackClassDef: backDef, inputClassDef: inputDef,
      lookaheadClassDef: lookDef, ruleSets: sets,
      backtrackCoverages: @[], inputCoverages: @[], lookaheadCoverages: @[],
      records: @[])
  else:
    raise newException(FontError, "unsupported ChainedSequenceContext format")

proc parseReverseChainSubst(bytes: openArray[uint8],
    off: int): ReverseChainSubst =
  # Parses a reverse chaining substitution.
  if off + 6 > bytes.len:
    raise newException(FontError, "short ReverseChainSingleSubst table")
  let format = readU16(bytes, off)
  if format == 1u16:
    let covOff = int(readU16(bytes, off + 2))
    let coverage =
      if covOff == 0: noCoverage()
      else: parseCoverage(bytes, off + covOff)
    let backCount = int(readU16(bytes, off + 4))
    if off + 6 + backCount * 2 > bytes.len:
      raise newException(FontError, "short ReverseChainSingleSubst table")
    let backCovs = parseCoverageList(bytes, off, off + 6, backCount)
    var p = off + 6 + backCount * 2
    if p + 2 > bytes.len:
      raise newException(FontError, "short ReverseChainSingleSubst table")
    let lookCount = int(readU16(bytes, p))
    p += 2
    if p + lookCount * 2 > bytes.len:
      raise newException(FontError, "short ReverseChainSingleSubst table")
    let lookCovs = parseCoverageList(bytes, off, p, lookCount)
    p += lookCount * 2
    if p + 2 > bytes.len:
      raise newException(FontError, "short ReverseChainSingleSubst table")
    let glyphCount = int(readU16(bytes, p))
    p += 2
    if p + glyphCount * 2 > bytes.len:
      raise newException(FontError, "short ReverseChainSingleSubst table")
    var subs = newSeq[uint32](glyphCount)
    for i in 0 ..< glyphCount:
      subs[i] = uint32(readU16(bytes, p + i * 2))
    ReverseChainSubst(coverage: coverage, backtrackCoverages: backCovs,
      lookaheadCoverages: lookCovs, substitutes: subs)
  elif format == 2u16:
    if off + 8 > bytes.len:
      raise newException(FontError, "short ReverseChainSingleSubst format 2")
    let covOff = readOffset32(bytes, off + 2)
    let coverage =
      if covOff == 0: noCoverage()
      else: parseCoverage(bytes, off + covOff)
    let backCount = int(readU16(bytes, off + 6))
    if off + 8 + backCount * 3 > bytes.len:
      raise newException(FontError, "short ReverseChainSingleSubst format 2")
    let backCovs = parseCoverageList24(bytes, off, off + 8, backCount)
    var p = off + 8 + backCount * 3
    if p + 2 > bytes.len:
      raise newException(FontError, "short ReverseChainSingleSubst format 2")
    let lookCount = int(readU16(bytes, p))
    p += 2
    if p + lookCount * 3 > bytes.len:
      raise newException(FontError, "short ReverseChainSingleSubst format 2")
    let lookCovs = parseCoverageList24(bytes, off, p, lookCount)
    p += lookCount * 3
    if p + 3 > bytes.len:
      raise newException(FontError, "short ReverseChainSingleSubst format 2")
    let glyphCount = int(readU24(bytes, p))
    p += 3
    if p + glyphCount * 3 > bytes.len:
      raise newException(FontError, "short ReverseChainSingleSubst format 2")
    var subs = newSeq[uint32](glyphCount)
    for i in 0 ..< glyphCount:
      subs[i] = readU24(bytes, p + i * 3)
    ReverseChainSubst(coverage: coverage, backtrackCoverages: backCovs,
      lookaheadCoverages: lookCovs, substitutes: subs)
  else:
    raise newException(FontError, "unsupported ReverseChainSingleSubst format")

proc parseLookup(bytes: openArray[uint8], tableOff, off: int): Lookup =
  # Parses one lookup with extension flattening.
  let base = tableOff + off
  if base + 6 > bytes.len:
    raise newException(FontError, "short Lookup table")
  let lookupType = readU16(bytes, base)
  let flag = readU16(bytes, base + 2)
  let subCount = int(readU16(bytes, base + 4))
  if base + 6 + subCount * 2 + (if (flag and
      LookupUseMarkFilteringSet) != 0u16: 2 else: 0) > bytes.len:
    raise newException(FontError, "short Lookup table")
  var markSet = 0u16
  if (flag and LookupUseMarkFilteringSet) != 0u16:
    markSet = readU16(bytes, base + 6 + subCount * 2)
  var subs: seq[SingleSubst] = @[]
  var multis: seq[MultipleSubst] = @[]
  var alts: seq[AlternateSubst] = @[]
  var ligs: seq[LigatureSubst] = @[]
  var ctxs: seq[ContextSubst] = @[]
  var chains: seq[ChainContextSubst] = @[]
  var revs: seq[ReverseChainSubst] = @[]
  var order: seq[LookupEntry] = @[]
  var isReverse = lookupType == GsubReverseChainSubst
  if lookupType == GsubSingleSubst:
    for i in 0 ..< subCount:
      let subOff = int(readU16(bytes, base + 6 + i * 2))
      subs.add(parseSingleSubst(bytes, base + subOff))
      order.add((lkSingle, subs.len - 1))
  elif lookupType == GsubMultipleSubst:
    for i in 0 ..< subCount:
      let subOff = int(readU16(bytes, base + 6 + i * 2))
      multis.add(parseMultipleSubst(bytes, base + subOff))
      order.add((lkMultiple, multis.len - 1))
  elif lookupType == GsubAlternateSubst:
    for i in 0 ..< subCount:
      let subOff = int(readU16(bytes, base + 6 + i * 2))
      alts.add(parseAlternateSubst(bytes, base + subOff))
      order.add((lkAlternate, alts.len - 1))
  elif lookupType == GsubLigatureSubst:
    for i in 0 ..< subCount:
      let subOff = int(readU16(bytes, base + 6 + i * 2))
      ligs.add(parseLigatureSubst(bytes, base + subOff))
      order.add((lkLigature, ligs.len - 1))
  elif lookupType == GsubContextSubst:
    for i in 0 ..< subCount:
      let subOff = int(readU16(bytes, base + 6 + i * 2))
      try:
        ctxs.add(parseContextSubst(bytes, base + subOff))
        order.add((lkContext, ctxs.len - 1))
      except FontError:
        # Skip unreadable or unsupported (wide) subtables.
        continue
  elif lookupType == GsubChainedContextSubst:
    for i in 0 ..< subCount:
      let subOff = int(readU16(bytes, base + 6 + i * 2))
      try:
        chains.add(parseChainContextSubst(bytes, base + subOff))
        order.add((lkChain, chains.len - 1))
      except FontError:
        continue
  elif lookupType == GsubReverseChainSubst:
    for i in 0 ..< subCount:
      let subOff = int(readU16(bytes, base + 6 + i * 2))
      try:
        revs.add(parseReverseChainSubst(bytes, base + subOff))
        order.add((lkReverse, revs.len - 1))
      except FontError:
        continue
  elif lookupType == GsubExtensionSubst:
    # Extension lookups flatten their inner subtables into the
    # corresponding sequences. A lookup is reverse if its first
    # extension wraps type 8, mirroring harfrust's is_reversed.
    if subCount > 0:
      let firstOff = int(readU16(bytes, base + 6))
      let extBase = base + firstOff
      if extBase + 8 <= bytes.len and readU16(bytes, extBase) == 1u16:
        isReverse = readU16(bytes, extBase + 2) == GsubReverseChainSubst
    for i in 0 ..< subCount:
      let subOff = int(readU16(bytes, base + 6 + i * 2))
      let extBase = base + subOff
      try:
        if extBase + 8 > bytes.len:
          raise newException(FontError, "short ExtensionSubst table")
        if readU16(bytes, extBase) != 1u16:
          raise newException(FontError, "unsupported ExtensionSubst format")
        let extType = readU16(bytes, extBase + 2)
        let extOffset = int(readU32(bytes, extBase + 4))
        if extOffset == 0 or extType == GsubExtensionSubst:
          continue
        let innerOff = extBase + extOffset
        case extType
        of GsubSingleSubst:
          subs.add(parseSingleSubst(bytes, innerOff))
          order.add((lkSingle, subs.len - 1))
        of GsubMultipleSubst:
          multis.add(parseMultipleSubst(bytes, innerOff))
          order.add((lkMultiple, multis.len - 1))
        of GsubAlternateSubst:
          alts.add(parseAlternateSubst(bytes, innerOff))
          order.add((lkAlternate, alts.len - 1))
        of GsubLigatureSubst:
          ligs.add(parseLigatureSubst(bytes, innerOff))
          order.add((lkLigature, ligs.len - 1))
        of GsubContextSubst:
          ctxs.add(parseContextSubst(bytes, innerOff))
          order.add((lkContext, ctxs.len - 1))
        of GsubChainedContextSubst:
          chains.add(parseChainContextSubst(bytes, innerOff))
          order.add((lkChain, chains.len - 1))
        of GsubReverseChainSubst:
          revs.add(parseReverseChainSubst(bytes, innerOff))
          order.add((lkReverse, revs.len - 1))
        else:
          continue
      except FontError:
        continue
  Lookup(lookupType: lookupType, lookupFlag: flag, markFilteringSet: markSet,
    isReverse: isReverse, singleSubsts: subs, multipleSubsts: multis,
    alternateSubsts: alts, ligatureSubsts: ligs, contextSubsts: ctxs,
    chainSubsts: chains, reverseSubsts: revs, order: order)

proc emptyLookup*(): Lookup =
  ## Placeholder for unreadable lookup slots; keeps feature references
  ## aligned.
  Lookup(lookupType: 0u16, lookupFlag: 0u16, markFilteringSet: 0u16,
    isReverse: false, singleSubsts: @[], multipleSubsts: @[],
    alternateSubsts: @[], ligatureSubsts: @[], contextSubsts: @[],
    chainSubsts: @[], reverseSubsts: @[], order: @[])

proc gsubLookupCount*(gsub: GsubData): int {.inline.} =
  ## Bounds for lookup indices: the full LookupList in both eager and
  ## lazy tables.
  if gsub.isNil:
    return 0
  max(gsub.table.lookups.len, gsub.table.parsed.len)

proc parsedLookup(gsub: GsubData, idx: int): ptr ParsedLookup =
  # Parses a deferred lookup body once; racing threads keep the first.
  gsub.data.sharedVar.parsed[idx].getOrPublish:
    var lk =
      try:
        parseLookup(gsub.font.bytes, gsub.lookupBase, gsub.offsets[idx])
      except FontError:
        emptyLookup()
    let filter = buildInputFilter(lk)
    ParsedLookup(lookup: move(lk), filter: filter)

proc gsubLookup*(gsub: GsubData, idx: int): lent Lookup =
  ## Borrows a lookup, parsing it on first use.
  if gsub.table.parsed.len == 0:
    return gsub.table.lookups[idx]
  gsub.parsedLookup(idx).lookup

when uncheckedShaping:
  # Wrapping signed overflow, not C undefined behavior, in position math.
  {.localPassC: "-fwrapv".}
  {.push checks: off.}
proc cachedInputFilter*(gsub: GsubData, idx: int): lent InputFilter {.inline.} =
  ## The filter of a lookup parsed through `gsubLookup`, else accept all.
  if idx >= 0 and idx < gsub.table.parsed.len:
    let p = gsub.data.sharedVar.parsed[idx].peek()
    if p != nil:
      return p.filter
  unfilteredInput
when uncheckedShaping:
  {.pop.}

proc getGsubLookup*(gsub: GsubData, idx: int): Lookup {.inline.} =
  ## Returns an owned copy of the parsed lookup.
  gsubLookup(gsub, idx)

proc parseGsubTable*(bytes: openArray[uint8], off: int): GsubData =
  ## Parses the full GSUB table eagerly.
  if off + 10 > bytes.len:
    raise newException(FontError, "short GSUB header")
  let scriptOff = int(readU16(bytes, off + 4))
  let featureOff = int(readU16(bytes, off + 6))
  let lookupOff = int(readU16(bytes, off + 8))
  let scripts = parseScriptList(bytes, off + scriptOff)
  let features = parseFeatureList(bytes, off + featureOff)
  let lookupBase = off + lookupOff
  let lookupCount = int(readU16(bytes, lookupBase))
  var lookups = newSeqOfCap[Lookup](lookupCount)
  if lookupBase + 2 + lookupCount * 2 > bytes.len:
    raise newException(FontError, "short LookupList")
  for i in 0 ..< lookupCount:
    let loff = int(readU16(bytes, lookupBase + 2 + i * 2))
    try:
      lookups.add(parseLookup(bytes, lookupBase, loff))
    except FontError:
      # Skip unreadable lookups but keep the slot so feature
      # references stay aligned (mirrors harfrust lazy lookup caching).
      lookups.add(emptyLookup())
  initGsubData(scripts, features, lookups)

proc parseGsub*(f: SfntFont): Option[GsubData] =
  ## Parses scripts and features eagerly (small, needed for feature
  ## resolution) and defers lookup bodies until first use. Lookup
  ## offsets are cheap u16 reads; bodies parse via `getGsubLookup`.
  let (ok, off, len) = f.tableData(TagGsub)
  if not ok or len < 10:
    return none(GsubData)
  try:
    let bytes {.cursor.} = f.bytes
    if off + 10 > bytes.len:
      raise newException(FontError, "short GSUB header")
    let scripts = parseScriptList(bytes, off + int(readU16(bytes, off + 4)))
    let features = parseFeatureList(bytes, off + int(readU16(bytes, off + 6)))
    let lookupBase = off + int(readU16(bytes, off + 8))
    let lookupCount = int(readU16(bytes, lookupBase))
    if lookupBase + 2 + lookupCount * 2 > bytes.len:
      raise newException(FontError, "short LookupList")
    var offsets = newSeq[int](lookupCount)
    for i in 0 ..< lookupCount:
      offsets[i] = int(readU16(bytes, lookupBase + 2 + i * 2))
    some(GsubData(data: box(GsubTable(scripts: scripts, features: features,
      font: f, lookupBase: lookupBase, offsets: offsets,
      parsed: newSeq[OnceCell[ParsedLookup]](lookupCount)))))
  except FontError:
    none(GsubData)

proc singleSubstitute*(sub: SingleSubst, gid: uint32,
    index: uint32): Option[uint32] =
  ## Applies one single substitution, none on a bad index.
  case sub.kind
  of ssDelta:
    let mask = if sub.wide: 0xFFFFFFi32 else: 0xFFFFi32
    some(uint32((int32(gid) + sub.delta) and mask))
  of ssArray:
    if int(index) < sub.substitutes.len:
      some(sub.substitutes[int(index)])
    else:
      none(uint32)
