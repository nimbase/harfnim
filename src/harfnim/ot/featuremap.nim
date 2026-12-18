## Lookup groups for one resolved OpenType language system.

import std/[macros, options, tables]
import ../buildmode
import ../feature
import ../oncecell
import ../tag
import ./gpos
import ./maskbits

# Shaping hot path: optimized builds drop runtime checks here (see
# buildmode.nim). Indexes stay guarded explicitly.
when uncheckedShaping:
  # Wrapping signed overflow, not C undefined behavior, in position math.
  {.localPassC: "-fwrapv".}
  {.push checks: off.}

type
  FeatureGroups = object
    known: array[DefaultFeature, int]
    custom: Table[uint32, int]
    # Groups hold feature-record indices. Repeated LangSys entries stay in
    # order without expanding their lookup lists in the cached plan.
    groups: seq[seq[uint16]]
    gsub: GsubData
    gpos: GposData

  LayoutFeatures* = object
    ## Features of one resolved language system, grouped for lookup. Copies
    ## are O(1) and share the groups. A default value has no features.
    data: Box[FeatureGroups]

  LookupGroup* = object
    ## The lookups of one feature. It borrows its `LayoutFeatures`, so use
    ## it only while that value is alive.
    source {.cursor.}: LayoutFeatures
    index: int

  FeatureStep* = object
    group: int
    mask*, value*, first*, past*: uint32

macro defaultIndex(tag: uint32): untyped =
  # Generate dispatch on the four-byte font tag from the default-feature enum.
  result = nnkCaseStmt.newTree(tag)
  for f in DefaultFeature:
    result.add nnkOfBranch.newTree(newLit(DefaultFeatureTags[f].toU32()), newLit(ord(f)))
  result.add nnkElse.newTree(newLit(-1))

func isNil*(features: LayoutFeatures): bool {.inline.} =
  ## True when no language system was resolved.
  features.data.isEmpty

template groupsOf(features: LayoutFeatures): lent FeatureGroups =
  features.data.unsafeGet()

func groupFor(features: FeatureGroups, tag: uint32): int =
  let i = defaultIndex(tag)
  if i >= 0: features.known[DefaultFeature(i)]
  else: features.custom.getOrDefault(tag)

func groupFor(features: LayoutFeatures, tag: uint32): int =
  if features.isNil: return 0
  features.groupsOf.groupFor(tag)

func collect(features: var FeatureGroups, records: openArray[tuple[tag: uint32, lookups: seq[uint16]]],
    lang: LangSys) =
  features.groups.setLen(1) # Slot zero represents a missing feature.
  template collectIndex(index: uint16) =
    if int(index) < records.len and records[index].lookups.len != 0:
      let tag = records[index].tag
      var group = features.groupFor(tag)
      if group == 0:
        group = features.groups.len
        let i = defaultIndex(tag)
        if i >= 0: features.known[DefaultFeature(i)] = group
        else: features.custom[tag] = group
        features.groups.add(default(seq[uint16]))
      features.groups[group].add(index)
  if lang.requiredFeature != 0xFFFF'u16:
    collectIndex(lang.requiredFeature)
  for index in lang.featureIndices:
    collectIndex(index)

proc collectFeatures*(gsub: GsubData, language: Option[LangSys]): LayoutFeatures {.inline.} =
  if language.isSome:
    var groups = FeatureGroups(gsub: gsub)
    groups.collect(gsub.features, language.get)
    result = LayoutFeatures(data: box(move(groups)))

proc collectFeatures*(gpos: GposData, language: Option[LangSys]): LayoutFeatures {.inline.} =
  if language.isSome:
    var groups = FeatureGroups(gpos: gpos)
    groups.collect(gpos.features, language.get)
    result = LayoutFeatures(data: box(move(groups)))

func lookupGroup*(features: LayoutFeatures, tag: uint32): LookupGroup {.inline.} =
  LookupGroup(source: features, index: features.groupFor(tag))

func isEmpty*(group: LookupGroup): bool = group.index == 0

iterator lookupLists*(group: LookupGroup): lent seq[uint16] =
  # Groups and steps are public, so a caller can pair them with another
  # LayoutFeatures: check each index against what it reads.
  if not group.isEmpty and not group.source.isNil:
    template source: untyped = group.source.groupsOf
    if group.index >= 0 and group.index < source.groups.len:
      for i in source.groups[group.index]:
        if not source.gsub.isNil:
          if int(i) < source.gsub.features.len:
            yield source.gsub.features[i].lookups
        elif not source.gpos.isNil:
          if int(i) < source.gpos.features.len:
            yield source.gpos.features[i].lookups

func lookupIndices*(group: LookupGroup): seq[uint16] =
  ## Returns an owned list for script plans with editable lookup arrays.
  for indices in group.lookupLists: result.add(indices)

func hasFeature*(features: LayoutFeatures, feature: DefaultFeature): bool {.inline.} =
  not features.isNil and features.groupsOf.known[feature] != 0

func lookupGroup*(features: LayoutFeatures, step: FeatureStep): LookupGroup {.inline.} =
  LookupGroup(source: features, index: step.group)

const ArabicPositioning = [dfAbvm, dfBlwm, dfMark, dfMkmk, dfCurs, dfDist]

func featureSteps*(features: LayoutFeatures, requests: openArray[Feature],
    arabicPositioning = false): seq[FeatureStep] =
  if features.isNil: return
  let features {.cursor.} = features.groupsOf
  var nextBit = 8'u32
  if arabicPositioning:
    for feature in ArabicPositioning:
      let (mask, value) = allocMaskBit(nextBit, 1)
      let group = features.known[feature]
      if group != 0:
        result.add FeatureStep(group: group, mask: mask, value: value,
          first: GlobalStart, past: GlobalEnd)
  for f in requests:
    if f.value == 0: continue
    let tag = f.tag.toU32()
    if arabicPositioning:
      let i = defaultIndex(tag)
      if i >= 0 and DefaultFeature(i) in ArabicPositioning: continue
    let (mask, value) = allocMaskBit(nextBit, f.value)
    if mask == 0:
      # The Arabic shaper can still allocate a later, smaller feature.
      if arabicPositioning: continue
      break
    let group = features.groupFor(tag)
    if group != 0:
      result.add FeatureStep(group: group, mask: mask, value: value,
        first: f.start, past: f.stop)

when uncheckedShaping:
  {.pop.}
