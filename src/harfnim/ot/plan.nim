## Font-bound lookup schedules shared by automatic and explicit shape plans.

import std/options
import ../feature
import ../oncecell
import ../tag
import ./map

type
  LayoutKind* = enum
    substitution, positioning
  LayoutTags* = array[LayoutKind, tuple[script, lang: Tag]]
  LayoutSchedule = object
    tags: LayoutTags
    features: seq[Feature]
    gsub: Option[GsubData]
    gpos: Option[GposData]
    tables: array[LayoutKind, LayoutFeatures]
    steps: array[LayoutKind, seq[FeatureStep]]
    arabicPositioning: seq[FeatureStep]

  CompiledLayout* = object
    ## Feature schedule for one font, script and language. Copies are O(1)
    ## and share the schedule, which never changes once compiled. A default
    ## value holds no schedule (`isNil`).
    data: Box[LayoutSchedule]

template schedule(plan: CompiledLayout): lent LayoutSchedule =
  plan.data.unsafeGet()

func isNil*(plan: CompiledLayout): bool {.inline.} =
  ## True for a default value that holds no schedule.
  plan.data.isEmpty

func tags*(plan: CompiledLayout): LayoutTags {.inline.} =
  ## Script and language tags per table.
  plan.schedule.tags

func features*(plan: CompiledLayout): lent seq[Feature] {.inline.} =
  ## Requested features.
  plan.schedule.features

func gsub*(plan: CompiledLayout): lent Option[GsubData] {.inline.} =
  ## GSUB table the schedule was compiled for.
  plan.schedule.gsub

func gpos*(plan: CompiledLayout): lent Option[GposData] {.inline.} =
  ## GPOS table the schedule was compiled for.
  plan.schedule.gpos

func tables*(plan: CompiledLayout): lent array[LayoutKind, LayoutFeatures] {.inline.} =
  ## Resolved features per table.
  plan.schedule.tables

func steps*(plan: CompiledLayout): lent array[LayoutKind, seq[FeatureStep]] {.inline.} =
  ## Feature steps per table.
  plan.schedule.steps

func arabicPositioning*(plan: CompiledLayout): lent seq[FeatureStep] {.inline.} =
  ## GPOS steps for the Arabic shaper.
  plan.schedule.arabicPositioning

func matches*(plan: CompiledLayout, gsub: Option[GsubData], gpos: Option[GposData],
    tags: LayoutTags, features: openArray[Feature]): bool =
  not plan.isNil and plan.tags == tags and plan.gsub == gsub and plan.gpos == gpos and
    plan.features == features

proc compileLayout*(gsub: Option[GsubData], gpos: Option[GposData],
    tags: LayoutTags, features: openArray[Feature]): CompiledLayout =
  var s = LayoutSchedule(tags: tags, features: @features, gsub: gsub, gpos: gpos)
  if gsub.isSome:
    let t = tags[substitution]
    s.tables[substitution] = gsub.get.layoutFeatures(t.script, t.lang)
  if gpos.isSome:
    let t = tags[positioning]
    s.tables[positioning] = gpos.get.layoutFeatures(t.script, t.lang)
    s.arabicPositioning = s.tables[positioning].featureSteps(features, true)
  for kind in LayoutKind:
    s.steps[kind] = s.tables[kind].featureSteps(features)
  CompiledLayout(data: box(move(s)))
