## Runs the libFuzzer probe of decoding in pieces over a fixed number of made-up inputs:
## streams of all three formats, whole, cut, changed and with bytes behind them, each with
## a limit near its size and cuts of its own.
##
## Seen to fail, each with one change to src/nimDeflate/pieces.nim:
## the last byte written changed: "bytes differ from the whole-buffer call's"
## `dst[written]` set to 0 on a pause: "a byte past written changed"
## `used` moved by 3 for a zlib trailer: "used 9, the whole-buffer call's is 10"
## a short trailer at the end called `isTruncated`: "status isTruncated, the whole-buffer
## call's is isNoChecksum"
## `consumed` one too high on a pause: "consumed is not within the input offered"
## `written` higher than the room: "written is not within the room offered"
## no end for an empty header with `final`: "asked for input after final"
## one byte of input left on a pause: "asked for input with bytes left"
## `fsNeedOutput` on every pause: "asked for room with room left"
## `total` one too high: "total is not the sum of written"
## a limit one too high: "total is over the limit"
## `used` one too high: "used is past the input accepted"
## In src/nimDeflate/pieceblocks.nim, the history of a full ring one byte short
## (`WindowSize - 1` in `remember`): "status isBadDistance, the whole-buffer call's is isOk"
## `used` counting the bytes of an open gzip header: "used moved before the header was
## accepted"
## `used` without the header while no block is read: "used is 0 after the header was
## accepted"
## `total` moved by a call after the end: "a call after fsDone changed something"
## `isOk` without `final`: "isOk before final"
## a byte taken behind a raw stream: "isOk after input past the stream's end"
##
## `next` reset in `remember` only for `written > WindowSize`: "bytes differ from the
## whole-buffer call's"
## a call that resumes a match refusing a distance of `WindowSize`: "status isBadDistance,
## the whole-buffer call's is isOk"
## `first < written - 1` in `remember`, which drops a lone byte past the ring's end:
## "bytes differ from the whole-buffer call's"
##
## In tests/utils/piecesprobe.nim: without `result[3] = 1` in `movingSizes` the test hangs,
## without `max` in `initRun` "total is over the limit", and without `n > 0` in `headerEnd`
## `nim asan` reports "applying zero offset to null pointer". With `damage` changing no byte:
## "no made-up input ended in {isBadBlockType, ...}".

import std/[assertions, random]
import nimDeflate/[crc32, deflate, inflate, pieces]
import utils/piecesprobe
from utils/deflatewrite import BitWriter, Token, put, putCode, putFixed, finish

const Rounds = 4000

proc madeUpData(rng: var Rand): seq[byte] =
  ## Noise, few symbols, runs, or a repeat of the start up to a window or more away.
  result = @[]
  case rng.rand(5)
  of 0:
    for _ in 1 .. rng.rand(400):
      result.add byte(rng.rand(255))
  of 1, 2:
    for _ in 1 .. rng.rand(1500):
      result.add byte(ord('a') + min(rng.rand(12), rng.rand(12)))
  of 3:
    for _ in 1 .. rng.rand(6):
      let b = byte(rng.rand(255))
      for _ in 1 .. rng.rand(700):
        result.add b
  of 4:
    result.setLen(rng.rand(32_000 .. 33_000) + 40)
    for i in 0 ..< 40:
      result[i] = byte(i + 1)
      result[result.len - 40 + i] = byte(i + 1)
  else:
    for _ in 1 .. rng.rand(3):
      result.add byte(rng.rand(255))

proc fullHeader(rng: var Rand): seq[byte] =
  ## A gzip header with extra field, name, comment and its own CRC.
  result = @[0x1F'u8, 0x8B, 8, 0x1E, 0, 0, 0, 0, 0, 255]
  let extra = rng.rand(300)
  result.add [byte(extra and 255), byte(extra shr 8)]
  for _ in 1 .. extra:
    result.add byte(rng.rand(255))
  for _ in 1 .. 2:
    for _ in 1 .. rng.rand(20):
      result.add byte(rng.rand(1 .. 255))
    result.add 0
  let crc = crc32(result)
  result.add [byte(crc and 255), byte((crc shr 8) and 255)]

proc encoded(rng: var Rand, format: DeflateFormat, data: openArray[byte]): seq[byte] =
  let level = rng.rand(9)
  case format
  of dfRaw:
    result = deflateRaw(data, level)
  of dfZlib:
    result = deflate(data, level)
  of dfGzip:
    result = gzip(data, level)
    if rng.rand(2) == 0:
      result = rng.fullHeader() & result[10 ..< result.len]

proc damage(rng: var Rand, stream: var seq[byte]) =
  ## Leaves a third of the streams as they are.
  case rng.rand(8)
  of 0, 1:
    stream.setLen(rng.rand(stream.len))
  of 2:
    stream.setLen(max(0, stream.len - rng.rand(12)))
  of 3, 4:
    let i = rng.rand(min(stream.high, 60)) # the header and the code tables
    stream[i] = stream[i] xor byte(1 shl rng.rand(7))
  of 5:
    for _ in 0 .. rng.rand(4):
      stream.add byte(rng.sample([0, 0, 0, 0x1F, 0x8B]))
  else:
    discard

proc madeUpSize(rng: var Rand): byte =
  case rng.rand(3)
  of 0:
    byte(rng.rand(2))
  of 1:
    byte(rng.rand(192 .. 255))
  else:
    byte(rng.rand(255))

proc madeUpInput(rng: var Rand): seq[byte] =
  let format = DeflateFormat(rng.rand(2))
  let data = rng.madeUpData()
  var stream = rng.encoded(format, data)
  var size = data.len
  if format == dfGzip and rng.rand(2) == 0:
    stream.add rng.encoded(format, data)
    size *= 2
  rng.damage(stream)
  let limit =
    case rng.rand(5)
    of 0:
      rng.rand(-1 .. size)
    of 1:
      size + rng.rand(-1 .. 1)
    else:
      65534
  let plusOne = clamp(limit + 1, 0, 65535)
  result =
    @[byte(format.ord + 4 * rng.rand(1)), byte(plusOne and 255), byte(plusOne shr 8)]
  for _ in 1 .. HeadSize - result.len:
    result.add rng.madeUpSize()
  result.add stream

proc farMatches(): seq[byte] =
  ## A fixed block: 40 literals, zeros up to 32,768 bytes, then four matches of distance
  ## 32,768, which read the literals again.
  var w = BitWriter()
  w.put(1, 1) # the last block
  w.put(1, 2) # fixed codes
  for b in 1 .. 40:
    w.putCode(0x30 + b, 8)
  w.putCode(0x30, 8) # a zero, which the next matches repeat
  for _ in 1 .. 126:
    w.putCode(0xC5, 8) # length 258
    w.putCode(0, 5) # distance 1
  for _ in 1 .. 21:
    w.putCode(8, 7) # length 10
    w.putCode(0, 5)
  w.putCode(7, 7) # length 9
  w.putCode(0, 5)
  for _ in 1 .. 4:
    w.putCode(8, 7)
    w.putCode(29, 5)
    w.put(8191, 13) # distance 32,768
  w.putCode(0, 7) # end of block
  result = w.finish()

proc farBack(at, distance: int): seq[byte] =
  ## A fixed block of 33,000 bytes of zeros with 40 literals at offset `at`, then one
  ## match of 40 bytes, `distance` back.
  var tokens: seq[Token] = @[]
  proc zeros(n: int) =
    tokens.add Token(value: 0)
    var left = n - 1
    while left >= 3: # the shortest match
      tokens.add Token(value: min(left, 258), dist: 1)
      left -= min(left, 258)
    for _ in 1 .. left:
      tokens.add Token(value: 0)

  zeros(at)
  for b in 1 .. 40:
    tokens.add Token(value: b)
  zeros(33_000 - at - 40)
  tokens.add Token(value: 40, dist: distance)
  var w = BitWriter()
  w.putFixed(tokens, true)
  result = w.finish()

proc main*() =
  # No stream, and heads that are cut short.
  for format in 0'u8 .. 7:
    for n in 1 .. HeadSize:
      var head = newSeq[byte](n)
      head[0] = format
      probePieces(head)
  probePieces([])
  # Sizes that are all 0 are not taken as they are: the stream would never end.
  probePieces(@[0'u8, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0] & deflateRaw([65'u8]))
  # A byte of input at a time into 64 KiB: the bits of a match of distance 32,768 are
  # complete in a call that has written nothing yet, so it reads the full history ring.
  const FarHead = [0'u8, 0xFF, 0xFF, 1, 1, 1, 1, 0xFF, 0xFF, 0xFF, 0xFF]
  doAssert probePieces(@FarHead & farMatches()) == isOk
  # Rooms of 32,768 bytes and then 5: the calls end inside the matches of distance 32,768.
  const SplitHead = [0'u8, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 223, 5, 5, 5]
  doAssert probePieces(@SplitHead & farMatches()) == isOk
  # Rooms of 100 bytes, then exactly 32,768, then more: the second call fills the ring
  # while its write position is at 100.
  const RingHead = [0'u8, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 100, 223, 0xFF, 0xFF]
  doAssert probePieces(@RingHead & farBack(13_000, 20_000)) == isOk
  # Rooms of 1, 1,024 and 31,744 bytes: the third call ends one byte past the ring's end,
  # and the match reads that byte.
  const PastHead = [0'u8, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 1, 192, 222, 0xFF]
  doAssert probePieces(@PastHead & farBack(32_768, 232)) == isOk

  var rng = initRand(1229)
  var seen: set[InflateStatus] = {}
  for _ in 1 .. Rounds:
    let input = rng.madeUpInput()
    try:
      seen.incl probePieces(input)
    except AssertionDefect:
      echo "failing input: ", input
      raise
  # Only a fixed buffer can be too large for its stream.
  let missing = {InflateStatus.low .. InflateStatus.high} - seen - {isTooShort}
  doAssert missing == {}, "no made-up input ended in " & $missing

when isMainModule:
  main()
