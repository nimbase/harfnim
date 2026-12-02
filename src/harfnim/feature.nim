when defined(nimony):
  {.pragma: valueRaises, raises.}
  type FeatureParseError = ErrorCode
else:
  {.pragma: valueRaises.}
  type FeatureParseError = ValueError

import ./compat
import std/strutils
import ./tag

type
  Feature* = object
    ## OpenType feature request over a cluster range.
    tag*: Tag
    ## Feature tag.
    value*: uint32
    ## Feature value; 0 disables.
    start*: uint32
    ## First cluster the feature applies to.
    stop*: uint32
    ## One past the last cluster the feature applies to.

const
  GlobalStart* = 0u32
    ## Cluster range start covering the whole buffer.
  GlobalEnd* = high(uint32)
    ## Cluster range end covering the whole buffer.

proc newFeature*(t: Tag, value: uint32, first, last: uint32): Feature =
  ## Builds a feature for the given cluster range.
  Feature(tag: t, value: value, start: first, stop: last)

proc globalFeature*(t: Tag, value: uint32 = 1): Feature =
  ## Builds a feature covering the whole buffer.
  Feature(tag: t, value: value, start: GlobalStart, stop: GlobalEnd)

proc withDefaultFeatures*(features: openArray[Feature]): seq[Feature] =
  ## Adds the standard shaping defaults for tags absent from `features`.
  ## Explicit settings, including disables, take precedence over defaults.
  const defaults = [
    "abvm", "blwm", "calt", "ccmp", "clig", "curs", "dist", "kern", "liga",
    "locl", "mark", "mkmk", "rlig", "rclt",
  ]
  result = newSeqOfCap[Feature](features.len + defaults.len)
  var mentioned = newSeqOfCap[Tag](features.len)
  for feature in features:
    result.add feature
    mentioned.add feature.tag
  for name in defaults:
    let tag = tagFromStr(name)
    if tag notin mentioned.toOpenArray(0, mentioned.len - 1):
      result.add globalFeature(tag)

proc isGlobal*(f: Feature): bool =
  ## True when the feature covers the whole buffer.
  f.start == GlobalStart and f.stop == GlobalEnd

proc `==`*(a, b: Feature): bool =
  ## True when tag, value, and range all match.
  a.tag == b.tag and a.value == b.value and a.start == b.start and a.stop == b.stop

# --- feature string parsing (hb-feature syntax) ---

type Parser = object
  # Single use hb-feature string cursor.
  s: string
  # Remaining input text.
  pos: int
  # Byte offset of the cursor.

proc atEnd(p: Parser): bool =
  # True when the cursor reached the input end.
  p.pos >= p.s.len
proc curr(p: Parser): char =
  # Returns the character under the cursor.
  p.s[p.pos]

proc skipSpaces(p: var Parser) =
  # Advances past ASCII whitespace.
  while not p.atEnd() and p.curr() in {' ', '\t', '\n', '\r'}:
    inc p.pos

proc consumeByte(p: var Parser, c: char): bool =
  # Consumes one expected byte; false when it is missing.
  if not p.atEnd() and p.s[p.pos] == c:
    inc p.pos
    true
  else:
    false

proc consumeQuote(p: var Parser): char =
  # Consumes an opening quote, if any; '\0' when absent.
  if not p.atEnd() and p.curr() in {'\'', '"'}:
    result = p.curr()
    inc p.pos
  else:
    result = '\0'

proc consumeTag(p: var Parser): tuple[ok: bool, tag: Tag] =
  # Consumes a 1 to 4 character tag name.
  let start = p.pos
  while not p.atEnd() and (p.curr().isAlphaNumeric() or p.curr() == '_'):
    inc p.pos
  let name = p.s[start ..< p.pos]
  if name.len == 0 or name.len > 4:
    return (false, tagFromStr("    "))
  (true, tagFromStr(name))

proc consumeI32(p: var Parser): tuple[ok: bool, v: int32] =
  # Consumes an optional signed integer.
  let start = p.pos
  if not p.atEnd() and p.curr() in {'-', '+'}:
    inc p.pos
  let ds = p.pos
  while not p.atEnd() and p.curr() in {'0' .. '9'}:
    inc p.pos
  if p.pos == ds:
    return (false, 0i32)
  try:
    (true, int32(parseInt(p.s[start ..< p.pos])))
  except FeatureParseError:
    (false, 0i32)

proc consumeBool(p: var Parser): tuple[ok: bool, v: bool] =
  # Consumes an on or off word.
  p.skipSpaces()
  let start = p.pos
  while not p.atEnd() and p.curr().isAlphaAscii():
    inc p.pos
  let w = p.s[start ..< p.pos].toLowerAscii()
  if w == "on":
    (true, true)
  elif w == "off":
    (true, false)
  else:
    p.pos = start
    (false, false)

proc parseFeature*(s: string): Feature {.valueRaises.} =
  ## Parses hb-feature syntax; raises ValueError on invalid input.
  var p = Parser(s: s, pos: 0)
  if s.len == 0:
    raiseValueError("invalid feature")
  var value = 1u32
  if not p.atEnd():
    if p.curr() == '-':
      value = 0u32
      inc p.pos
    elif p.curr() == '+':
      value = 1u32
      inc p.pos
  p.skipSpaces()
  let q = p.consumeQuote()
  let (tok, t) = p.consumeTag()
  if not tok:
    raiseValueError("invalid feature")
  var tag = t
  if q != '\0':
    if not p.consumeByte(q):
      raiseValueError("invalid feature")
  p.skipSpaces()
  var start = GlobalStart
  var stop = GlobalEnd
  if p.consumeByte('['):
    let (sok, sv) = p.consumeI32()
    start = if sok: cast[uint32](sv) else: 0u32
    if not p.atEnd() and p.curr() in {':', ';'}:
      inc p.pos
      let (eok, ev) = p.consumeI32()
      stop = if eok: cast[uint32](ev) else: GlobalEnd
    else:
      if sok and start != GlobalEnd:
        stop = start + 1
      else:
        stop = GlobalEnd
    if not p.consumeByte(']'):
      raiseValueError("invalid feature")
  let hadEqual = p.consumeByte('=')
  let (iok, iv) = p.consumeI32()
  let (bok, bv) = if not iok: p.consumeBool() else: (false, false)
  if hadEqual and not iok and not bok:
    raiseValueError("invalid feature")
  if iok:
    value = cast[uint32](iv)
  elif bok:
    value = if bv: 1u32 else: 0u32
  p.skipSpaces()
  if not p.atEnd():
    raiseValueError("invalid feature")
  Feature(tag: tag, value: value, start: start, stop: stop)
