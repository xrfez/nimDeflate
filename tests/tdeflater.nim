## Compressing a buffer at a time against `deflateRaw`, `deflate` and `gzip`, whose bytes
## it must give. tflush.nim checks a stream with flushes in it.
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
## Passing `status` on from a pause (src/nimDeflate/pieces.nim, `initFeedResult`) failed
## "$ of a paused result holds isOk".
## Too little room in `finished`, or tables at level 0, changed the bytes held.
## Starting the Adler-32 at 0, or leaving out `addHeader`, failed "nothing, 0 bytes, dfZlib,
## level 0: output bytes differ", leaving out `addTrailer` "output length differs". A
## checksum over all of `src` and not what was taken failed "text, 131073 bytes, dfZlib" and
## "dfGzip". Capping gzip's length at 2^32 - 1 failed "length modulo 2^32". A `BufferSize` of
## three windows did not compile.
## In src/nimDeflate/private/deflatekernel.nim, `rebase`: without the comparison
## "entry 64196 became -1340"; leaving out `previous` raised an IndexDefect; leaving
## out `indexed` failed "text, 131073 bytes, level 1"; leaving out `matched` failed "noise
## with repeats, 300000 bytes, level 1", and without its `max` "the last match was dropped:
## -46555".
## In `fastSteps`, ending a step over noise at `bound`, or not keeping `matched` from call
## to call, failed "noise with repeats, 300000 bytes, level 1".
##
## With `--mm:refc`: `before` as a `let` in `checkRebase` failed its first assertion, and
## a `let` in "aCopyGoesItsOwnWay", made a `var` once the original had gone on, failed
## "a block is larger than its cost".
##
## In src/nimDeflate/deflater.nim:
## A `level` that reads zeros as level 0 failed "var is not `initDeflater(dfRaw)`". A field
## that holds the level itself, with a default of 6, fails for `var`, a field, an array
## element and a moved-from value, and in a `const` for `newSeq` and `setLen` too.
## In `initDeflater`, setting the level before `checkLevel` failed "dfRaw after level -1"
## with -d:danger (an IndexDefect without it),
## and setting the Adler-32 after it "dfZlib after level -1".
## In deflatekernel.nim, `rebase` without `max` raised an IndexDefect at -7.
##
## `slide` keeps the start of an open block that may still go out stored. Without that
## line everything here passes, as it must: no block of more than 32,768 bytes is ever
## stored. The line holds `start >= 0` for `store` without leaning on that proof.

import std/[assertions, importutils, random, sequtils, strutils]
import nimDeflate
from nimDeflate/private/deflatekernel import
  Window, initHistory, initTokens, rebase, tokenize
import utils/[bytefixtures, pieceschedules, wholestream]

const
  Levels = 0 .. 9
  Untouched = 0xA5'u8

proc expected(data: seq[byte], format: DeflateFormat, level: int): Inflated =
  ## What a finished stream reports, in the form `checkSchedule` compares with.
  Inflated(status: isOk, data: data.packed(format, level), used: data.len)

proc check(
    data: seq[byte],
    want: Inflated,
    format: DeflateFormat,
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

  var s = initDeflater(format, level)
  var dst = newSeq[byte](max(cuts.firstOut, cuts.outChunk) + 1)
  let label =
    name & ", " & $data.len & " bytes, " & $format & ", level " & $level & ", " & $cuts &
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
        for format in DeflateFormat:
          let want = expected(data, format, level)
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
              data.check(
                want, format, level, cuts, name, (way and 1) != 0, (way and 2) != 0
              )

  block oneByteBuffers:
    for level in Levels:
      for n in [0, 1, 2, 3, 4, 7, 257, 258, 259, 512, 513, 514, 515]:
        let data = pages(n)
        for format in DeflateFormat:
          let want = expected(data, format, level)
          for late in [false, true]:
            for dropsFinal in [false, true]:
              let cuts = Cuts(firstIn: 0, firstOut: 0, inChunk: 1, outChunk: 1)
              data.check(
                want, format, level, cuts, "one byte at a time", late, dropsFinal
              )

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
        for format in DeflateFormat:
          let want = expected(data, format, level)
          let odd = Cuts(firstIn: 1, firstOut: 0, inChunk: 9973, outChunk: 1009)
          data.check(want, format, level, odd, name, late = true, dropsFinal = true)
          let lastByte =
            Cuts(firstIn: n - 1, firstOut: 65536, inChunk: 1, outChunk: 65536)
          data.check(want, format, level, lastByte, name)

proc checkBlockEnds() =
  # Noise makes about one token a byte, so the first block ends at, just before or
  # just after the end of the input. The input comes a byte at a time around there.
  for n in 16383 .. 16400:
    let data = noise(n)
    for level in [1, 6]:
      let cuts = Cuts(firstIn: 16300, firstOut: 999, inChunk: 1, outChunk: 999)
      for format in DeflateFormat:
        data.check(
          expected(data, format, level),
          format,
          level,
          cuts,
          "a full block",
          late = true,
        )

proc checkLookAhead() =
  # The last step of this input reads 508 bytes from its start.
  let data = chainOfMatches(250)
  let cuts = Cuts(firstIn: 1, firstOut: 70_000, inChunk: 1, outChunk: 70_000)
  for level in 4 .. 9:
    for format in DeflateFormat:
      data.check(
        expected(data, format, level), format, level, cuts, "chain", late = true
      )

proc checkLevels() =
  let data = mixed(300_000)
  for level in Levels:
    let cuts = Cuts(firstIn: 0, firstOut: 100, inChunk: 40_009, outChunk: 5003)
    for format in DeflateFormat:
      data.check(expected(data, format, level), format, level, cuts, "mixed")

proc checkNoiseSteps() =
  # Levels 1 to 3 count the literals in a row to know where to search next, also over
  # the calls and when the buffer slides.
  let data = noiseWithRepeats(300_000)
  for level in 1 .. 3:
    for cuts in [
      Cuts(firstIn: 0, firstOut: 100, inChunk: 40_009, outChunk: 5003),
      Cuts(firstIn: 1, firstOut: 0, inChunk: 97, outChunk: 70_000),
    ]:
      for format in DeflateFormat:
        data.check(
          expected(data, format, level), format, level, cuts, "noise with repeats"
        )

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
      for format in DeflateFormat:
        let data = mixed(rng.rand(100_000 .. 250_000))
        var s = initDeflater(format, level)
        let got = s.feedAtRandom(rng, data, maxIn, maxOut)
        doAssert got == data.packed(format, level),
          "random cuts, " & $format & ", level " & $level & ", " & $maxIn & " in, " &
            $maxOut & " out"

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

type Holder = object
  deflater: Deflater

proc packedBytes(s: Deflater, data: seq[byte]): seq[byte] =
  var copy = s
  var dst = newSeq[byte](data.len + 100)
  let r = copy.feed(data, dst, final = true)
  doAssert r.ok
  result = dst[0 ..< r.written]

proc packedText(s: Deflater, data: seq[byte]): seq[byte] =
  var copy = s
  var text = newString(data.len)
  for i, b in data:
    text[i] = char(b)
  var dst = newSeq[byte](data.len + 100)
  let r = copy.feed(text, dst, final = true)
  doAssert r.ok
  result = dst[0 ..< r.written]

proc flushed(s: Deflater, data: seq[byte]): seq[byte] =
  ## What a flush gives before any input and after `data`.
  var copy = s
  var dst = newSeq[byte](data.len + 100)
  let before = copy.flush(dst)
  result = dst[0 ..< before.written]
  discard copy.feed(data, dst)
  let r = copy.flush(dst)
  doAssert r.state == fsNeedInput
  result.add dst.toOpenArray(0, r.written - 1)

proc results(s: Deflater, data: seq[byte]): array[3, seq[byte]] =
  [s.packedBytes(data), s.packedText(data), s.flushed(data)]

proc unmade(data: seq[byte]): seq[(string, array[3, seq[byte]])] =
  ## The results of each way to have a `Deflater` without `initDeflater`.
  result = @[]
  var declared: Deflater
  result.add ("var", declared.results(data))
  result.add ("default", default(Deflater).results(data))
  result.add ("Deflater()", Deflater().results(data))
  var holder: Holder
  result.add ("field", holder.deflater.results(data))
  var two: array[2, Deflater]
  result.add ("array", two[1].results(data))
  var made = newSeq[Deflater](2)
  result.add ("newSeq", made[1].results(data))
  var grown: seq[Deflater]
  grown.setLen(2)
  result.add ("setLen", grown[1].results(data))
  var cleared = initDeflater(dfGzip, 9)
  reset(cleared)
  result.add ("reset", cleared.results(data))
  var source = initDeflater(dfGzip, 9)
  let target = move(source)
  doAssert target.packedBytes(data) == gzip(data, 9)
  result.add ("moved from", source.results(data))

proc checkUnmade() =
  let data = mixed(20_000)
  # The data tells level 6 from the levels around it and from stored.
  for level in [0, 5, 7]:
    doAssert deflateRaw(data, level) != deflateRaw(data, 6), "level " & $level
  let want = initDeflater(dfRaw).results(data)
  doAssert want[0] == deflateRaw(data, 6)
  for (way, got) in unmade(data):
    doAssert got == want, way & " is not `initDeflater(dfRaw)`"

  # Nim 2.2 cannot run `feed` in a `const`: its compile-time interpreter has no `copyMem`.
  when (NimMajor, NimMinor) >= (2, 4):
    const inConst = unmade(mixed(2000))
    let wantConst = initDeflater(dfRaw).results(mixed(2000))
    for (way, got) in inConst:
      doAssert got == wantConst, way & " in a const is not `initDeflater(dfRaw)`"

proc checkSurvivor(format: DeflateFormat, level: int, data: seq[byte]) =
  ## A program that catches the `RangeDefect` of a build without range checks must not be
  ## left with a `Deflater` that holds the wrong level. It takes this form, a local set
  ## inside the `try`, for the C code to write the result straight into `s`.
  var s: Deflater
  var stopped = false
  {.push rangeChecks: off.}
  try:
    s = initDeflater(format, level)
  except RangeDefect:
    stopped = true
  {.pop.}
  doAssert stopped, "level " & $level & " went on"
  # A stream of `format` at level 6: level and checksum are both in order.
  doAssert s.packedBytes(data) == data.packed(format, 6),
    $format & " after level " & $level

proc checkWrongLevel() =
  let data = mixed(20_000)
  for format in DeflateFormat:
    for level in [-1, 10, 1_000_000]:
      checkSurvivor(format, level, data)

proc checkValue() =
  block pausedResult:
    var s = initDeflater(dfRaw)
    var noRoom: array[0, byte]
    let r = s.feed([1'u8], noRoom)
    doAssert r.state == fsNeedInput and r.status == isTruncated and not r.ok
    doAssert "isOk" notin $r, "$ of a paused result holds isOk"

  block headerAtOnce:
    # A reader learns the format before the first block is complete.
    for (format, size) in [(dfRaw, 0), (dfZlib, 2), (dfGzip, 10)]:
      var s = initDeflater(format, 9)
      var dst: array[64, byte]
      let r = s.feed([], dst)
      doAssert r.state == fsNeedInput and r.used == 0 and r.written == size and
        dst[0 ..< size] == packed([], format, 9)[0 ..< size], "header, " & $format

  block lengthPast4GiB:
    # As if 2 bytes less than 4 GiB had gone before, so that this input passes the
    # mark. Gzip stores the length modulo 2^32, in the last four bytes.
    var s = initDeflater(dfGzip)
    privateAccess(Deflater)
    s.used = (1'i64 shl 32) - 2
    var dst: array[64, byte]
    let data = [1'u8, 2, 3, 4, 5]
    let r = s.feed(data, dst, final = true)
    doAssert r.ok and r.used == (1'i64 shl 32) + 3
    let want = gzip(data)[0 .. ^5] & @[3'u8, 0, 0, 0]
    doAssert dst[0 ..< r.written] == want, "length modulo 2^32"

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
  # `var`: with refc a `let` made from a variable shares its sequences.
  var before = h
  h.rebase(2 * Window)
  privateAccess(typeof(h))
  for (old, new) in [(before.heads, h.heads), (before.previous, h.previous)]:
    doAssert old.anyIt(it in 1 .. 2 * Window) and old.anyIt(it > 2 * Window)
    for i, entry in old:
      doAssert new[i] == max(0, entry - 2 * Window),
        "entry " & $entry & " became " & $new[i]
  doAssert h.indexed == before.indexed - 2 * Window, "the next byte to index"
  doAssert before.matched > 2 * Window
  doAssert h.matched == before.matched - 2 * Window, "the end of the last match"
  h.rebase(2 * Window)
  doAssert h.matched == 0, "the last match was dropped: " & $h.matched

proc checkMemory() =
  # At level 0 the last block is a full one and takes the trailer with it.
  let data = noise(150_000) & newSeq[byte](4 * 65535 - 150_000)
  for format in DeflateFormat:
    for level in Levels:
      let want = if level == 0: 196_623 else: 558_613
      var s = initDeflater(format, level)
      var dst = newSeq[byte](400_000)
      doAssert s.heldBytes == 0, "memory before the first `feed`"
      for final in [false, true]:
        discard s.feed(data, dst, final)
        doAssert s.heldBytes == want,
          $format & ", level " & $level & " holds " & $s.heldBytes
      # The marker of a flush comes behind a full block.
      s = initDeflater(format, level)
      discard s.feed(data.toOpenArray(0, 65534), dst)
      discard s.flush(dst.toOpenArray(0, 9))
      doAssert s.heldBytes == want, "a flush holds " & $s.heldBytes
  doAssert sizeof(Deflater) < 3000

proc checkRoundTrip() =
  let data = mixed(400_000)
  for level in Levels:
    for format in DeflateFormat:
      var packer = initDeflater(format, level)
      var unpacker = initInflater(format, data.len)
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
      doAssert back == data, "round trip, " & $format & ", level " & $level

proc main() =
  checkSmallCuts()
  checkLengths()
  checkBlockEnds()
  checkLookAhead()
  checkLevels()
  checkNoiseSteps()
  checkRandomCuts()
  checkEnd()
  checkValue()
  checkUnmade()
  checkWrongLevel()
  checkRebase()
  checkMemory()
  checkRoundTrip()

when isMainModule:
  main()
