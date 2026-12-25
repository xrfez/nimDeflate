## Compressing a buffer at a time against `deflateRaw`, whose bytes it must give.
##
## Changes to src/nimDeflate/deflater.nim that were seen to fail:
## A `LookAhead` of 506 or 258 failed "chain, level 9". Nothing else here notices 506:
## the chain's last step reads 508 bytes, and no input is known that reads all 513.
## Sliding by `keep` and not by whole windows failed "text, 131073 bytes, level 1".
## Leaving out `rebase` raised an IndexDefect.
## Setting `ending` before all input of the call was taken changed the bytes.
## `held >= StoredSize` failed "text, 65535 bytes, level 0: reported isOk before final".
## Dropping `isFull` failed "noise, 32767 bytes: asked for input after final". Ending a
## block without `ending` failed "one byte, level 1".
## Going on after `done` failed "nothing, level 0: excess output".
## Copying to an empty `dst` raised an IndexDefect.
## Leaving out `outcome` failed "$ of a paused result holds isOk". Without the check of
## `format` nothing was raised.
## Too little room in `finished`, or tables at level 0, changed the bytes held.
## In src/nimDeflate/private/deflatekernel.nim, `rebase`: without the comparison
## "entry 64196 became -1340"; leaving out `previous` raised an IndexDefect; leaving
## out `indexed` failed "text, 131073 bytes, level 1".
##
## `slide` keeps the start of an open block that may still go out stored. Without that
## condition everything here passes: no input is known that needs it.

import std/[assertions, importutils, random, sequtils, strutils]
import nimDeflate
import nimDeflate/deflater
from nimDeflate/private/deflatekernel import
  Window, initHistory, initTokens, rebase, tokenize
import utils/[bytefixtures, pieceschedules]

const
  Levels = 0 .. 9
  Untouched = 0xA5'u8

proc expected(data: seq[byte], level: int): Inflated =
  ## What a finished stream reports, in the form `checkSchedule` compares with.
  Inflated(status: isOk, data: deflateRaw(data, level), used: data.len)

proc check(
    data: seq[byte],
    want: Inflated,
    level: int,
    cuts: Cuts,
    name: string,
    late = false,
    dropsFinal = false,
) =
  proc resume(
      s: var Deflater, src: openArray[byte], dst: var openArray[byte], final: bool
  ): FeedResult =
    s.feed(src, dst, final)

  var s = initDeflater(dfRaw, level)
  var dst = newSeq[byte](max(cuts.firstOut, cuts.outChunk) + 1)
  let label =
    name & ", " & $data.len & " bytes, level " & $level & ", " & $cuts &
    (if late: ", late final" else: "") & (if dropsFinal: ", final said once" else: "")
  s.checkSchedule(
    resume,
    data,
    want,
    cuts,
    label,
    dst,
    late,
    needsFinal = true,
    dropsFinal = dropsFinal,
  )

proc fewSymbols(n: int): seq[byte] =
  ## Seven byte values: short matches at every distance.
  result = randomBytes(n, seed = 9, range = 7)

proc mixed(n: int): seq[byte] =
  ## Parts of every kind, so that blocks begin and end anywhere.
  while result.len < n:
    result.add pages(30_000)
    result.add noise(20_011)
    result.add newSeq[byte](70_001)
    result.add fewSymbols(25_003)
  result.setLen(n)

proc checkSmallCuts() =
  block everySingleCut:
    for (name, data) in [
      ("nothing", newSeq[byte]()),
      ("one byte", @[65'u8]),
      ("text", pages(50)),
      ("noise", noise(20)),
      ("zeros", newSeq[byte](30)),
    ]:
      for level in [0, 1, 6]:
        let want = expected(data, level)
        for i in 0 .. data.len:
          for o in 0 .. want.data.len:
            # The flag late or in time, repeated or not: one of the four a cut.
            let way = i + o
            let cuts = Cuts(
              firstIn: i,
              firstOut: o,
              inChunk: max(1, data.len),
              outChunk: want.data.len + 1,
            )
            data.check(want, level, cuts, name, (way and 1) != 0, (way and 2) != 0)

  block oneByteBuffers:
    for level in Levels:
      for n in [0, 1, 2, 3, 4, 7, 257, 258, 259, 512, 513, 514, 515]:
        let data = pages(n)
        let want = expected(data, level)
        for late in [false, true]:
          for dropsFinal in [false, true]:
            let cuts = Cuts(firstIn: 0, firstOut: 0, inChunk: 1, outChunk: 1)
            data.check(want, level, cuts, "one byte at a time", late, dropsFinal)

proc checkLengths() =
  ## The places where the buffer fills up, a stored block ends or matches change.
  for n in [
    3, 258, 513, 514, 32767, 32768, 32769, 65534, 65535, 65536, 65537, 131071, 131072,
    131073, 131585, 196609,
  ]:
    for (name, data) in [
      ("text", pages(n)), ("noise", noise(n)), ("zeros", newSeq[byte](n))
    ]:
      for level in [0, 1, 6]:
        let want = expected(data, level)
        let odd = Cuts(firstIn: 1, firstOut: 0, inChunk: 9973, outChunk: 1009)
        data.check(want, level, odd, name, late = true, dropsFinal = true)
        let lastByte =
          Cuts(firstIn: n - 1, firstOut: 65536, inChunk: 1, outChunk: 65536)
        data.check(want, level, lastByte, name)

proc checkBlockEnds() =
  # Noise makes about one token a byte, so the first block ends at, just before or
  # just after the end of the input. The input comes a byte at a time around there.
  for n in 16383 .. 16400:
    let data = noise(n)
    for level in [1, 6]:
      let cuts = Cuts(firstIn: 16300, firstOut: 999, inChunk: 1, outChunk: 999)
      data.check(expected(data, level), level, cuts, "a full block", late = true)

proc checkLookAhead() =
  # The last step of this input reads 508 bytes from its start.
  let data = chainOfMatches(250)
  let cuts = Cuts(firstIn: 1, firstOut: 70_000, inChunk: 1, outChunk: 70_000)
  for level in 4 .. 9:
    data.check(expected(data, level), level, cuts, "chain", late = true)

proc checkLevels() =
  let data = mixed(300_000)
  for level in Levels:
    let cuts = Cuts(firstIn: 0, firstOut: 100, inChunk: 40_009, outChunk: 5003)
    data.check(expected(data, level), level, cuts, "mixed")

proc feedAtRandom(
    s: var Deflater, rng: var Rand, data: openArray[byte], maxIn, maxOut: int
): seq[byte] =
  ## Feeds all of `data`, with empty input and no room now and then. Nothing behind
  ## `written` may change.
  let blank = newSeqWith(maxOut, Untouched)
  var dst: seq[byte]
  var pos = 0
  var state = fsNeedInput
  while state != fsDone:
    let n = min(rng.rand(0 .. maxIn), data.len - pos)
    let room = rng.rand(0 .. maxOut)
    let final = pos + n == data.len and rng.rand(1) == 0
    dst = blank
    let r =
      s.feed(data.toOpenArray(pos, pos + n - 1), dst.toOpenArray(0, room - 1), final)
    doAssert dst.toOpenArray(r.written, dst.high) ==
      blank.toOpenArray(r.written, blank.high), "wrote behind `written`"
    result.add dst.toOpenArray(0, r.written - 1)
    pos += r.consumed
    doAssert r.used == pos and r.total == result.len, "counts differ"
    doAssert r.state != fsNeedInput or (r.consumed == n and not final),
      "asked for input with some left"
    doAssert r.state != fsNeedOutput or r.written == room,
      "asked for room with some left"
    state = r.state
  doAssert pos == data.len, "the stream ended early"

proc checkRandomCuts() =
  var rng = initRand(20261225)
  for (maxIn, maxOut) in [(300, 300), (5000, 40), (70_000, 70_000), (400_000, 5000)]:
    for level in [0, 1, 4, 6]:
      let data = mixed(rng.rand(100_000 .. 250_000))
      var s = initDeflater(dfRaw, level)
      let got = s.feedAtRandom(rng, data, maxIn, maxOut)
      doAssert got == deflateRaw(data, level),
        "random cuts, level " & $level & ", " & $maxIn & " in, " & $maxOut & " out"

proc checkEnd() =
  let data = noise(200_000)
  let want = deflateRaw(data, 6)

  block finalIsRemembered:
    # The input fits into the buffer, so the first call takes it all.
    let part = data[0 ..< 100_000]
    var s = initDeflater(dfRaw)
    var dst = newSeq[byte](200_000)
    let first = s.feed(part, dst.toOpenArray(0, 9), final = true)
    doAssert first.state == fsNeedOutput, "ten bytes hold no block of noise"
    var got = dst[0 ..< first.written]
    let second = s.feed(part.toOpenArray(first.consumed, part.high), dst, final = true)
    got.add dst.toOpenArray(0, second.written - 1)
    doAssert second.ok and got == deflateRaw(part), "stream in two calls"

  block finalWithNoInputLeft:
    # `final` comes alone while a block waits for room, and is not repeated.
    var s = initDeflater(dfRaw)
    var dst = newSeq[byte](200_000)
    let part = data[0 ..< 20_000]
    let first = s.feed(part, dst.toOpenArray(0, 9))
    doAssert first.state == fsNeedOutput and first.consumed == part.len
    var got = dst[0 ..< 10]
    let second = s.feed([], dst.toOpenArray(0, 9), final = true)
    doAssert second.state == fsNeedOutput
    got.add dst.toOpenArray(0, 9)
    let third = s.feed([1'u8, 2, 3], dst)
    doAssert third.state == fsDone and third.consumed == 0 and third.used == part.len,
      "`final` was forgotten, or later input taken"
    got.add dst.toOpenArray(0, third.written - 1)
    doAssert got == deflateRaw(part), "`final` with no input"

  block finalOnAnInputNotTaken:
    # The call says `final` but leaves input, and the later calls do not repeat it.
    var s = initDeflater(dfRaw)
    var dst = newSeq[byte](300_000)
    let first = s.feed(data, dst.toOpenArray(0, 9), final = true)
    doAssert first.state == fsNeedOutput and first.consumed < data.len
    var got = dst[0 ..< first.written]
    let second = s.feed(data.toOpenArray(first.consumed, data.high), dst)
    doAssert second.state == fsNeedInput, "`final` was kept before all input was in"
    got.add dst.toOpenArray(0, second.written - 1)
    let third = s.feed([], dst, final = true)
    got.add dst.toOpenArray(0, third.written - 1)
    doAssert third.ok and got == want, "stream after an early `final`"

  block afterTheEnd:
    var s = initDeflater(dfRaw)
    var dst = newSeq[byte](300_000)
    doAssert s.feed(data, dst, final = true).ok
    for final in [false, true]:
      let again = s.feed(data, dst, final)
      doAssert again.ok and again.consumed == 0 and again.written == 0 and
        again.used == data.len and again.total == want.len, "a call after `fsDone`"

proc checkValue() =
  block defaultValue:
    var s = default(Deflater)
    var dst: array[64, byte]
    let r = s.feed([1'u8, 2, 3], dst, final = true)
    doAssert r.ok and dst[0 ..< r.written] == deflateRaw([1'u8, 2, 3], 0),
      "a default value stores"

  block pausedResult:
    var s = initDeflater(dfRaw)
    var noRoom: array[0, byte]
    let r = s.feed([1'u8], noRoom)
    doAssert r.state == fsNeedInput and r.status == isTruncated and not r.ok
    doAssert "isOk" notin $r, "$ of a paused result holds isOk"

  block otherFormats:
    for format in [dfZlib, dfGzip]:
      doAssertRaises AssertionDefect:
        discard initDeflater(format)

  block aCopyGoesItsOwnWay:
    let data = mixed(150_000)
    var s = initDeflater(dfRaw)
    var dst = newSeq[byte](200_000)
    let first = s.feed(data, dst)
    let head = dst[0 ..< first.written]
    var copy = s
    var other = newSeq[byte](200_000)
    let tail = noise(60_000)
    let a = s.feed(tail, dst, final = true)
    let b = copy.feed([], other, final = true)
    doAssert a.ok and head & dst[0 ..< a.written] == deflateRaw(data & tail)
    doAssert b.ok and head & other[0 ..< b.written] == deflateRaw(data), "copy"

proc heldBytes(s: Deflater): int =
  ## What `s` has on the heap.
  privateAccess(Deflater)
  privateAccess(typeof(s.tokens))
  privateAccess(typeof(s.history))
  result = s.buffer.capacity + s.finished.capacity
  result += 6 * s.tokens.items.capacity
  result += 4 * (s.history.heads.capacity + s.history.previous.capacity)

proc checkRebase() =
  ## Every position moves back, and one that was dropped becomes 0, "none", not a
  ## negative number, which would wrap to a valid position after 2 GiB.
  let data = noise(3 * Window)
  var h = initHistory[int32](data.len, 1)
  var tokens = initTokens(0, data.len)
  while tokens.stop < data.len:
    tokens = initTokens(tokens.stop, data.len)
    h.tokenize(tokens, data, data.len, 1)
  let before = h
  h.rebase(2 * Window)
  privateAccess(typeof(h))
  for (old, new) in [(before.heads, h.heads), (before.previous, h.previous)]:
    doAssert old.anyIt(it in 1 .. 2 * Window) and old.anyIt(it > 2 * Window)
    for i, entry in old:
      doAssert new[i] == max(0, entry - 2 * Window),
        "entry " & $entry & " became " & $new[i]
  doAssert h.indexed == before.indexed - 2 * Window, "the next byte to index"

proc checkMemory() =
  let data = noise(150_000) & newSeq[byte](150_000)
  for level in Levels:
    let want = if level == 0: 196_623 else: 558_613
    var s = initDeflater(dfRaw, level)
    var dst = newSeq[byte](400_000)
    doAssert s.heldBytes == 0, "memory before the first `feed`"
    for final in [false, true]:
      discard s.feed(data, dst, final)
      doAssert s.heldBytes == want, "level " & $level & " holds " & $s.heldBytes
  doAssert sizeof(Deflater) < 3000

proc checkRoundTrip() =
  let data = mixed(400_000)
  for level in Levels:
    var packer = initDeflater(dfRaw, level)
    var unpacker = initInflater(dfRaw, data.len)
    var packed, output: array[4096, byte]
    var back: seq[byte]
    var pos = 0
    var state = fsNeedInput
    while state != fsDone:
      let r = packer.feed(data.toOpenArray(pos, data.high), packed, final = true)
      pos += r.consumed
      state = r.state
      var taken = 0
      var room = true
      while room:
        let u = unpacker.feed(
          packed.toOpenArray(taken, r.written - 1), output, final = state == fsDone
        )
        taken += u.consumed
        back.add output.toOpenArray(0, u.written - 1)
        room = u.state == fsNeedOutput
        if u.state == fsDone:
          doAssert u.ok and state == fsDone and taken == r.written, "round trip"
    doAssert back == data, "round trip, level " & $level

proc main() =
  checkSmallCuts()
  checkLengths()
  checkBlockEnds()
  checkLookAhead()
  checkLevels()
  checkRandomCuts()
  checkEnd()
  checkValue()
  checkRebase()
  checkMemory()
  checkRoundTrip()

when isMainModule:
  main()
