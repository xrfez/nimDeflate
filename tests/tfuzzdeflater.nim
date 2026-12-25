## Runs the libFuzzer probe of compressing in pieces over a fixed number of made-up inputs:
## all three formats at every level, data of literals, copies and noise up to 300,000
## bytes, each with cuts and a way to say `final` of its own.
##
## Seen to fail, each with one change to src/nimDeflate/deflater.nim:
## a `LookAhead` of 258 or 259: "more bytes than the whole-buffer call's". From 260 on it
## passes, and only tdeflater.nim notices
## `held >= StoredSize` in `findBlockEnd`: "done before final"
## sliding by `keep` and not by whole windows: "bytes differ from the whole-buffer call's"
## `rebase` left out, or `isFull` dropped: an IndexDefect
## gzip's checksum over bytes taken before: "bytes differ from the whole-buffer call's"
## no trailer: "fewer bytes than the whole-buffer call's"
## `consumed` one too high: "consumed is not within the input offered"
## `written` one too high: "written is not within the room offered"
## `used` one too high: "used is not the sum of consumed"
## `total` one too high: "total is not the sum of written"
## `dst[written]` set to 0: "a byte past written changed"
## `take` leaving the last byte: "asked for input with bytes left"
## `handOver` leaving the last byte of room: "asked for room with room left"
## `handOver` asking for room when `dst` is exactly full: "asked for room and then wrote
## nothing"
## input taken while the stream is ending: "took input after final"
## `final` with no input ignored: "asked for input after final"
## an empty call ending the stream, or `final` kept before all input of its call was taken:
## "done before final"
## `isTruncated` at the end: "a finished stream is not ok"
## `total` moved by a call after the end: "a call after fsDone changed something"
## `copyMem` in `handOver` with nothing to copy: an IndexDefect
##
## In tests/utils/deflaterprobe.nim: without the end of `CutCalls` the test hangs; without
## `parts.len - pos` for a part cut short, or `start` for a copy from before the data, an
## IndexDefect; without `limit` "the parts go past the limit". With level 0 only: "no
## made-up input reached {rStored}". `MaxSlowData` is about time alone: nothing here fails
## without it.

import std/[assertions, random]
import utils/deflaterprobe

const Rounds = 150

proc madeUpSize(rng: var Rand): byte =
  case rng.rand(3)
  of 0:
    byte(rng.rand(2))
  of 1:
    byte(rng.rand(192 .. 255))
  else:
    byte(rng.rand(255))

func part(kind, shape: int): byte =
  ## The first byte of a part, as `expand` reads it.
  byte(kind + shape shl 2)

proc madeUpPart(rng: var Rand): seq[byte] =
  let kind = rng.rand(3)
  if kind == 0:
    let size = rng.rand(1 .. 32)
    result = @[part(kind, size - 1)]
    for _ in 1 .. size:
      result.add byte(rng.rand(255))
  else:
    let shapes =
      if rng.rand(5) == 0:
        32 .. 63
      else:
        0 .. 48 # up to 131,073 or 8,000 bytes
    result = @[part(kind, rng.rand(shapes))]
    if kind != 2:
      result.add byte(rng.rand(255))

proc madeUpInput(rng: var Rand): seq[byte] =
  result = @[byte(rng.rand(15)), byte(rng.rand(9))]
  for _ in 3 .. HeadSize:
    result.add rng.madeUpSize()
  for _ in 1 .. rng.rand(30):
    result.add rng.madeUpPart()

proc byteByByte(rng: var Rand): seq[byte] =
  ## Each byte is a piece of its own, so the match search stops for more input at every
  ## place. Few values and then a long copy, over and over: where a copy begins, a search
  ## often finds a short match, a longer one a byte further on and then 258 bytes.
  result = @[byte(rng.rand(15)), byte(rng.rand(4 .. 9)), 1, 1, 1, 1]
  for _ in 1 .. 4:
    result.add rng.madeUpSize()
  for _ in 1 .. 6:
    result.add [part(3, rng.rand(32 .. 45)), byte(rng.rand(2 .. 11))]
    result.add [part(1, rng.rand(37 .. 41)), byte(rng.rand(128 .. 255))]

proc probe(input: seq[byte]): set[Reach] =
  ## Prints the input of any failure: an IndexDefect says less than an assertion.
  try:
    result = probeDeflater(input)
  except Defect:
    echo "failing input: ", input
    raise

proc main*() =
  # No data, and heads that are cut short.
  for first in 0'u8 .. 15:
    for n in [1, 5, HeadSize]: # before the sizes, among them, after them
      var head = newSeq[byte](n)
      head[0] = first
      discard probe(head)
  discard probe(@[])
  # Nothing offered in any of the first calls, and a part cut short: 1 byte of 32.
  discard probe(@[0'u8, 6, 0, 0, 0, 0, 0, 0, 0, 0, part(0, 31), 65])
  # Level 0 and exactly one full block, which waits for the byte that says it is not the
  # last. None comes: `final` does, alone.
  discard probe(@[4'u8, 0, 1, 1, 1, 1, 64, 64, 64, 64, part(2, 58)])
  # Parts of 131,073 bytes: the third is cut at the limit.
  doAssert expand([part(2, 63), part(2, 63), part(2, 63)]).len == MaxData,
    "the parts go past the limit"

  var rng = initRand(1951)
  var seen: set[Reach] = {}
  for i in 1 .. Rounds:
    let input =
      if i mod 3 == 0:
        rng.byteByByte()
      else:
        rng.madeUpInput()
    seen.incl probe(input)
  let missing = {Reach.low .. Reach.high} - seen
  doAssert missing == {}, "no made-up input reached " & $missing

when isMainModule:
  main()
