import std/options

import ../buildmode
import ../buffer
import ../feature
import ../scale
import ../tag
import ../varstore
import ./apply
import ./featuremap

export apply, featuremap

# Shaping hot path: optimized builds drop runtime checks here (see
# buildmode.nim). Indexes stay guarded explicitly.
when uncheckedShaping:
  # Wrapping signed overflow, not C undefined behavior, in position math.
  {.localPassC: "-fwrapv".}
  {.push checks: off.}

proc findScript*(gsub: GsubData, scriptTag: Tag): Option[int] =
  ## Finds the script record, falling back to DFLT.
  for i, s in gsub.scripts:
    if s.tag == scriptTag.toU32():
      return some(i)
  let dflt = defaultScriptTag().toU32()
  for i, s in gsub.scripts:
    if s.tag == dflt:
      return some(i)
  none(int)

proc findScriptGpos*(gpos: GposData, scriptTag: Tag): Option[int] =
  ## Finds the GPOS script record, falling back to DFLT.
  for i, s in gpos.scripts:
    if s.tag == scriptTag.toU32():
      return some(i)
  let dflt = defaultScriptTag().toU32()
  for i, s in gpos.scripts:
    if s.tag == dflt:
      return some(i)
  none(int)

proc resolveLangSys*(script: ScriptTable, langTag: Tag): Option[LangSys] =
  ## Resolves the language system, falling back to default.
  for l in script.langSys:
    if l.tag == langTag.toU32():
      return some(l.lang)
  script.defaultLang

proc gsubLangSys*(gsub: GsubData, scriptTag, langTag: Tag): Option[LangSys] =
  ## Resolves the LangSys once per shape; callers reuse it for every
  ## feature tag instead of rebuilding the full feature list.
  let si = findScript(gsub, scriptTag)
  if si.isNone:
    return none(LangSys)
  resolveLangSys(gsub.scripts[si.get].script, langTag)

proc gposLangSys*(gpos: GposData, scriptTag, langTag: Tag): Option[LangSys] =
  ## Resolves the GPOS LangSys once per shape.
  let si = findScriptGpos(gpos, scriptTag)
  if si.isNone:
    return none(LangSys)
  resolveLangSys(gpos.scripts[si.get].script, langTag)

proc layoutFeatures*(gsub: GsubData, scriptTag, langTag: Tag): LayoutFeatures {.inline.} =
  collectFeatures(gsub, gsubLangSys(gsub, scriptTag, langTag))

proc layoutFeatures*(gpos: GposData, scriptTag, langTag: Tag): LayoutFeatures {.inline.} =
  collectFeatures(gpos, gposLangSys(gpos, scriptTag, langTag))

proc gsubLookupsForLang*(gsub: GsubData, lang: LangSys,
    tagU32: uint32): seq[uint16] =
  ## Direct tag lookup without building the intermediate available list.
  ## Accumulates across duplicate tags like the old lookupsForTag.
  result = @[]
  if lang.requiredFeature != 0xFFFFu16 and
      int(lang.requiredFeature) < gsub.features.len:
    let f = gsub.features[int(lang.requiredFeature)]
    if f.tag == tagU32:
      result.add(f.lookups)
  for fi in lang.featureIndices:
    if int(fi) < gsub.features.len:
      let f = gsub.features[int(fi)]
      if f.tag == tagU32:
        result.add(f.lookups)

proc gposLookupsForLang*(gpos: GposData, lang: LangSys,
    tagU32: uint32): seq[uint16] =
  ## Direct GPOS tag lookup without intermediate lists.
  result = @[]
  if lang.requiredFeature != 0xFFFFu16 and
      int(lang.requiredFeature) < gpos.features.len:
    let f = gpos.features[int(lang.requiredFeature)]
    if f.tag == tagU32:
      result.add(f.lookups)
  for fi in lang.featureIndices:
    if int(fi) < gpos.features.len:
      let f = gpos.features[int(fi)]
      if f.tag == tagU32:
        result.add(f.lookups)

proc gsubLookupsForTag*(gsub: GsubData, scriptTag, langTag: Tag,
    tagU32: uint32): seq[uint16] =
  ## Resolves the LangSys and looks up one feature tag.
  let lang = gsubLangSys(gsub, scriptTag, langTag)
  if lang.isNone:
    return @[]
  gsubLookupsForLang(gsub, lang.get, tagU32)

proc gposLookupsForTag*(gpos: GposData, scriptTag, langTag: Tag,
    tagU32: uint32): seq[uint16] =
  ## Resolves the GPOS LangSys and looks up one feature tag.
  let lang = gposLangSys(gpos, scriptTag, langTag)
  if lang.isNone:
    return @[]
  gposLookupsForLang(gpos, lang.get, tagU32)

proc gsubFeaturesFor*(gsub: GsubData, scriptTag, langTag: Tag): seq[
    tuple[tag: uint32, lookups: seq[uint16]]] =
  ## Lists features with lookups; kept for compat, off the hot path.
  let si = findScript(gsub, scriptTag)
  if si.isNone:
    return @[]
  let lang = resolveLangSys(gsub.scripts[si.get].script, langTag)
  if lang.isNone:
    return @[]
  let ls = lang.get
  result = @[]
  if ls.requiredFeature != 0xFFFFu16 and int(ls.requiredFeature) <
      gsub.features.len:
    let f = gsub.features[int(ls.requiredFeature)]
    result.add(f)
  for fi in ls.featureIndices:
    if int(fi) < gsub.features.len:
      result.add(gsub.features[int(fi)])

proc applySubstLookups*(buf: var Buffer, gsub: GsubData, group: LookupGroup,
    mask: uint32, perSyllable: bool, glyphs: var GlyphDigest) =
  if buf.isEmpty() or mask == 0: return
  for indices in group.lookupLists:
    for id in indices:
      buf.applySubstLookup(gsub, id, mask, perSyllable, glyphs)

proc applySubstLookups*(buf: var Buffer, gsub: GsubData, group: LookupGroup,
    mask: uint32, perSyllable = false) =
  if buf.isEmpty() or mask == 0: return
  var glyphs = buf.glyphDigest()
  buf.applySubstLookups(gsub, group, mask, perSyllable, glyphs)

func isGlobal(step: FeatureStep): bool {.inline.} =
  step.first == GlobalStart and step.past == GlobalEnd

proc setGlobalMasks(buf: var Buffer, steps: openArray[FeatureStep]) =
  # Steps own disjoint mask bits, and glyphs created by a lookup inherit
  # their source glyph's mask, so global features can be tagged in one
  # pass before any lookup runs.
  var mask, value = 0u32
  for step in steps:
    if step.isGlobal:
      mask = mask or step.mask
      value = value or (step.value and step.mask)
  buf.setMasks(value, mask, GlobalStart, GlobalEnd)

proc applyGsubFeatures*(buf: var Buffer, gsub: GsubData,
    features: LayoutFeatures, steps: openArray[FeatureStep]) =
  if steps.len == 0: return
  var glyphs = buf.glyphDigest()
  buf.setGlobalMasks(steps)
  for step in steps:
    if not step.isGlobal:
      buf.setMasks(step.value, step.mask, step.first, step.past)
    buf.applySubstLookups(gsub, features.lookupGroup(step), step.mask, false,
      glyphs)

proc applyGsubFeatures*(buf: var Buffer, gsub: GsubData, scriptTag,
    langTag: Tag, features: openArray[Feature]) =
  ## Applies requested GSUB features with fresh masks.
  if features.len == 0: return
  let resolved = gsub.layoutFeatures(scriptTag, langTag)
  buf.applyGsubFeatures(gsub, resolved, resolved.featureSteps(features))

proc gposFeaturesFor*(gpos: GposData, scriptTag, langTag: Tag): seq[
    tuple[tag: uint32, lookups: seq[uint16]]] =
  ## Lists GPOS features with lookups; kept for compat, off the hot path.
  let si = findScriptGpos(gpos, scriptTag)
  if si.isNone:
    return @[]
  let lang = resolveLangSys(gpos.scripts[si.get].script, langTag)
  if lang.isNone:
    return @[]
  let ls = lang.get
  result = @[]
  if ls.requiredFeature != 0xFFFFu16 and int(ls.requiredFeature) <
      gpos.features.len:
    let f = gpos.features[int(ls.requiredFeature)]
    result.add(f)
  for fi in ls.featureIndices:
    if int(fi) < gpos.features.len:
      result.add(gpos.features[int(fi)])

proc applyGposFeatures*(buf: var Buffer, gpos: GposData,
    features: LayoutFeatures, steps: openArray[FeatureStep], scale: Scale,
    store: VarStore, coords: seq[float32]) =
  if steps.len == 0: return
  let glyphs = buf.positionGlyphs()
  buf.setGlobalMasks(steps)
  for step in steps:
    if not step.isGlobal:
      buf.setMasks(step.value, step.mask, step.first, step.past)
    for indices in features.lookupGroup(step).lookupLists:
      buf.applyPosLookups(gpos, indices, step.mask, scale, glyphs, store, coords)

proc applyGposFeatures*(buf: var Buffer, gpos: GposData, scriptTag,
    langTag: Tag, features: openArray[Feature], scale: Scale,
    store: VarStore = VarStore(), coords: seq[float32] = @[]) =
  ## Applies requested GPOS features with fresh masks.
  if features.len == 0: return
  let resolved = gpos.layoutFeatures(scriptTag, langTag)
  if not resolved.isNil and not buf.havePositions:
    buf.clearPositions()
  buf.applyGposFeatures(gpos, resolved, resolved.featureSteps(features), scale,
    store, coords)

when uncheckedShaping:
  {.pop.}
