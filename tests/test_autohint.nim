## Autohint target/scale parity (no font needed).
##
## Verifies target coverage (Mono/Normal/Light/Lcd/VerticalLcd/Full),
## fixed-point helpers against FreeType values, and Scale flag rules.

import std/unittest
import harfnim

test "fixed helpers match FreeType":
  check fixedMul(1000, 67109) == 1024
  check fixedDiv(64, 3) == 1398101
  check pixRound(100) == 128
  check pixRound(130) == 128
  check pixFloor(100) == 64

test "scale flags cover all targets":
  let upem = 2048i32
  let n = newScale(20.0, upem, false, smoothTarget(smNormal))
  check (n.flags and sfStemAdjust) != 0
  check (n.flags and sfNoHorizontal) == 0
  let li = newScale(20.0, upem, false, smoothTarget(smLight))
  check (li.flags and sfNoHorizontal) != 0
  check (li.flags and sfStemAdjust) == 0
  let full = newScale(20.0, upem, false, smoothTarget(smFull))
  check full.hasFlag(sfHorizontalSnap)
  check full.hasFlag(sfVerticalSnap)
  check full.hasFlag(sfStemAdjust)
  check not full.hasFlag(sfNoHorizontal)
  check not full.hasFlag(sfMono)
  let fullPreserve = newScale(20.0, upem, false, smoothTarget(smFull, preserve = true))
  check fullPreserve.flags == li.flags
  let mono = newScale(20.0, upem, false, monoTarget())
  check (mono.flags and sfMono) != 0
  check (mono.flags and sfHorizontalSnap) != 0
  check (mono.flags and sfVerticalSnap) != 0
  let lcd = newScale(20.0, upem, false, smoothTarget(smLcd))
  check (lcd.flags and sfHorizontalSnap) != 0
  check (lcd.flags and sfNoHorizontal) != 0
  let vlcd = newScale(20.0, upem, false,
    smoothTarget(smVerticalLcd))
  check (vlcd.flags and sfVerticalSnap) != 0
  let pres = newScale(20.0, upem, false,
    smoothTarget(smNormal, true, true))
  check (pres.flags and sfNoHorizontal) != 0

test "ppem scale matches skrifa vectors":
  # 16px on 1000upem -> 67109 (scraped from FreeType session).
  let s = newScale(16.0, 1000, false, smoothTarget(smNormal))
  check s.xScale == 67109
  check s.yScale == 67109
