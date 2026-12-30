## Compressing a buffer at a time against `deflateRaw`, `deflate` and `gzip`, whose bytes
## it must give. With flushes in it the stream must bring a reader all input up to each
## one, and its bytes must not depend on how input and output are cut.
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
## to call, failed "noise with repeats, 300000 bytes, level 1". Counting the bytes of
## flushed blocks of one or two bytes as indexed failed "a repeat of short blocks was not
## found".
##
## With `--mm:refc`: `before` as a `let` in `checkRebase` failed its first assertion, and
## a `let` in "aCopyGoesItsOwnWay", made a `var` once the original had gone on, failed
## "a block is larger than its cost".
##
## With `flush`, in src/nimDeflate/deflater.nim:
## Setting `flushing` with nothing new failed "flush at 0: flushed twice", and setting it
## once the stream was ending "a flush after `final`".
## Flushing only for `s.start >= 0` failed "flush at 200000: the reader has 0 bytes".
## Leaving out `shift < s.filled` in `slide` raised an IndexDefect at 131072.
## Not ending the block for a flush in `findBlockEnd`, at level 0 or above it, failed "the
## reader has 0 bytes".
## Taking a block that ends the buffer for the last one in a flush under way failed
## "`final` in a flush".
## Without `addMarker` it failed "no marker". Not setting `flushing` back wrote markers
## until `dst` was full.
## Forgetting the flush when `feed` came with input failed "cuts changed a flushed stream".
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
import utils/[bytefixtures, pieceschedules]

const
  Levels = 0 .. 9
  Untouched = 0xA5'u8

proc packed(data: openArray[byte], format: DeflateFormat, level = 6): seq[byte] =
  ## The stream of the whole-buffer call.
  case format
  of dfRaw:
    result = deflateRaw(data, level)
  of dfZlib:
    result = deflate(data, level)
  of dfGzip:
    result = gzip(data, level)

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

type Connection = object
  ## A `Deflater` and, at the other end, an `Inflater` that decodes what was sent.
  packer: Deflater
  unpacker: Inflater
  sent, received: seq[byte]

proc connect(format: DeflateFormat, level, size: int): Connection =
  Connection(packer: initDeflater(format, level), unpacker: initInflater(format, size))

proc deliver(c: var Connection, bytes: openArray[byte], final = false) =
  c.sent.add bytes
  var output: array[4096, byte]
  var pos = 0
  var going = true
  while going:
    let r = c.unpacker.feed(bytes.toOpenArray(pos, bytes.high), output, final)
    pos += r.consumed
    c.received.add output.toOpenArray(0, r.written - 1)
    going = r.state == fsNeedOutput
    doAssert r.state != fsDone or (r.ok and final), "the reader stopped early"
  doAssert pos == bytes.len, "bytes behind the end of the stream"

proc storedBlocks(data: openArray[byte], last: bool): seq[byte] =
  ## `data` at level 0, written without the library.
  var pos = 0
  while true:
    let n = min(data.len - pos, 65535)
    let ends = pos + n == data.len
    result.add [
      byte(ord(last and ends)),
      byte(n and 255),
      byte(n shr 8),
      byte(not n and 255),
      byte((not n shr 8) and 255),
    ]
    if n > 0: # a slice of an empty source would compute an address from nil
      result.add data.toOpenArray(pos, pos + n - 1)
    pos += n
    if ends:
      break

const Marker = [0'u8, 0, 255, 255]

proc feedPart(
    s: var Deflater,
    data: openArray[byte],
    start, stop: int,
    dst: var openArray[byte],
    final = false,
): FeedResult =
  # A slice of an empty source would compute an address from nil.
  if start < stop:
    result = s.feed(data.toOpenArray(start, stop - 1), dst, final)
  else:
    result = s.feed([], dst, final)

proc flushedAt(
    data: seq[byte], places: openArray[int], format: DeflateFormat, level: int
): seq[byte] =
  ## The stream with a flush at each of `places`, input and output uncut. After each one
  ## the reader has everything, and a second one writes nothing.
  let label = $format & ", level " & $level & ", " & $data.len & " bytes, flush at "
  var c = connect(format, level, data.len)
  var dst = newSeq[byte](data.len + data.len div 8 + 200)
  var pos, flushed = 0
  for place in places:
    var r = c.packer.feedPart(data, pos, place, dst)
    doAssert r.state == fsNeedInput
    c.deliver(dst.toOpenArray(0, r.written - 1))
    let headerOnly = place == 0
    r = c.packer.flush(dst)
    doAssert r.state == fsNeedInput and r.consumed == 0 and r.used == place,
      label & $place & ": " & $r
    c.deliver(dst.toOpenArray(0, r.written - 1))
    doAssert r.total == c.sent.len, label & $place & ": total"
    doAssert c.received == data[0 ..< place],
      label & $place & ": the reader has " & $c.received.len & " bytes"
    doAssert headerOnly or c.sent[^4 .. ^1] == Marker, label & $place & ": no marker"
    doAssert place > flushed or r.written == 0, label & $place & ": flushed twice"
    r = c.packer.flush(dst)
    doAssert r.state == fsNeedInput and r.written == 0,
      label & $place & ": a second flush wrote " & $r.written & " bytes"
    pos = place
    flushed = place
  let r = c.packer.feedPart(data, pos, data.len, dst, final = true)
  doAssert r.ok and r.used == data.len, label & "end"
  c.deliver(dst.toOpenArray(0, r.written - 1), final = true)
  doAssert c.received == data, label & "all"
  if level == 0 and format == dfRaw:
    var want: seq[byte]
    pos = 0
    for place in places:
      if place > pos:
        want.add storedBlocks(data[pos ..< place], last = false)
        want.add [0'u8, 0, 0, 255, 255]
        pos = place
    want.add storedBlocks(data[pos .. ^1], last = true)
    doAssert c.sent == want, label & "stored blocks"
  result = c.sent

proc flushedAtRandom(
    data: seq[byte],
    places: openArray[int],
    format: DeflateFormat,
    level: int,
    rng: var Rand,
    maxIn, maxOut: int,
): seq[byte] =
  ## The same stream with input and output cut. A flush begins as soon as its input was
  ## taken, whether or not output waits, and `feed` may end one that `flush` began.
  var s = initDeflater(format, level)
  var dst = newSeq[byte](maxOut)
  var pos = 0
  var state = fsNeedInput
  for i in 0 .. places.len:
    let stop =
      if i < places.len:
        places[i]
      else:
        data.len
    let isEnd = i == places.len
    while pos < stop or (isEnd and state != fsDone):
      let n = min(rng.rand(0 .. maxIn), stop - pos)
      let room = rng.rand(0 .. maxOut)
      let final = isEnd and pos + n == stop
      let r = s.feedPart(data, pos, pos + n, dst.toOpenArray(0, room - 1), final)
      result.add dst.toOpenArray(0, r.written - 1)
      pos += r.consumed
      state = r.state
    var flushing = not isEnd
    while flushing:
      let room = rng.rand(0 .. maxOut)
      let r = s.flush(dst.toOpenArray(0, room - 1))
      result.add dst.toOpenArray(0, r.written - 1)
      doAssert r.state == fsNeedInput or r.written == room, "room left in a flush"
      flushing = r.state == fsNeedOutput and rng.rand(3) > 0

proc checkFlushPlaces() =
  block nothingYet:
    # Only the header goes out, and the stream stays that of the whole-buffer call.
    for level in [0, 1, 6]:
      for format in DeflateFormat:
        let data = pages(300)
        doAssert data.flushedAt([0, 0], format, level) == data.packed(format, level),
          "a flush before any input"
        doAssert newSeq[byte]().flushedAt([0], format, level) ==
          packed([], format, level), "a flush of an empty stream"

  block besideABlockEnd:
    for n in 16383 .. 16400:
      discard noise(20_000).flushedAt([n], dfRaw, 6)
    for n in [65534, 65535, 65536, 131069, 131070, 131071]:
      discard noise(140_000).flushedAt([n], dfRaw, 0)

  block beforeTheEnd:
    # The last block is then an empty one, and nothing before it changes.
    for (level, last) in [
      (0, @[1'u8, 0, 0, 255, 255]), (1, @[3'u8, 0]), (6, @[3'u8, 0])
    ]:
      let data = pages(700)
      let got = data.flushedAt([700], dfRaw, level)
      doAssert got[^last.len .. ^1] == last, "the end after a flush"
      doAssert got[^(last.len + 4) .. ^(last.len + 1)] == Marker

  block aFullBuffer:
    # The flush leaves the buffer full with nothing in it to keep at level 0.
    for level in [0, 1, 6]:
      let size = 4 * Window
      discard mixed(size + 50_000).flushedAt([size], dfRaw, level)
      discard mixed(2 * size + 9).flushedAt([size, 2 * size], dfRaw, level)

  block aBlockWithoutItsStart:
    # At 200,000 the buffer has already dropped the first byte of the open block.
    discard newSeq[byte](300_000).flushedAt([200_000], dfRaw, 1)

  block matchesReachBack:
    let once = noise(1000)
    let stream = (once & once).flushedAt([1000], dfRaw, 6)
    doAssert stream.len < once.flushedAt([1000], dfRaw, 6).len + 40,
      "the history was lost in the flush"

  block shortBlocksUntilTheBufferSlides:
    # No search in a block of one or two bytes indexes anything, so more than a window
    # of them is not indexed yet when the buffer is full and drops the first.
    const Size = 4 * Window
    const Start = Size - Window - 4
    var data = noise(Size)
    data.add data[Size - 20_000 ..< Size - 15_000]
    var s = initDeflater(dfRaw, 1)
    var stream: seq[byte]
    var dst = newSeq[byte](120_000)

    proc send(first, last: int, final = false) =
      var r = s.feed(data.toOpenArray(first, last), dst, final)
      stream.add dst.toOpenArray(0, r.written - 1)
      if not final:
        r = s.flush(dst)
        stream.add dst.toOpenArray(0, r.written - 1)
      doAssert r.state == (if final: fsDone else: fsNeedInput)

    send(0, Start - 1)
    for pos in countup(Start, Size - 2, 2):
      send(pos, pos + 1)
    let before = stream.len
    send(Size, data.high, final = true)
    let back = inflateRaw(stream, data.len)
    doAssert back.ok and back.data == data, "short blocks until the buffer slides"
    doAssert stream.len < before + 200, "a repeat of short blocks was not found"

proc checkFlushRoom() =
  ## Every room for the first call, so that `dst` ends at each byte of the marker, then
  ## calls with 0 to 6 bytes. `flush` or `feed` ends the flush.
  for (name, data) in [("text", pages(60)), ("one byte", @[65'u8])]:
    for level in [0, 1, 6]:
      for format in DeflateFormat:
        let want = data.flushedAt([data.len], format, level)
        for first in 0 .. want.len:
          for room in 0 .. 6:
            for byFeed in [false, true]:
              var s = initDeflater(format, level)
              var dst: array[200, byte]
              var got: seq[byte]
              var r = s.feed(data, dst.toOpenArray(0, -1))
              doAssert r.consumed == data.len or format != dfRaw
              if r.consumed == 0: # the header had no room
                r = s.feed(data, dst.toOpenArray(0, 9))
                got.add dst.toOpenArray(0, r.written - 1)
              r = s.flush(dst.toOpenArray(0, first - 1))
              got.add dst.toOpenArray(0, r.written - 1)
              var calls = 0
              while r.state == fsNeedOutput:
                # Now and then no room at all, and always some when `room` is 0.
                let n =
                  if calls mod 3 == 1:
                    0
                  else:
                    max(1, room)
                r =
                  if byFeed:
                    s.feed([], dst.toOpenArray(0, n - 1))
                  else:
                    s.flush(dst.toOpenArray(0, n - 1))
                doAssert r.written == n or r.state == fsNeedInput
                got.add dst.toOpenArray(0, r.written - 1)
                inc calls
              doAssert s.flush(dst).written == 0, "a second marker"
              r = s.feed([], dst, final = true)
              got.add dst.toOpenArray(0, r.written - 1)
              doAssert r.ok and got == want,
                name & ", " & $format & ", level " & $level & ", " & $first & " then " &
                  $room & " bytes of room" & (if byFeed: ", ended by feed" else: "")

proc checkFlushCuts() =
  var rng = initRand(31)
  for (maxIn, maxOut) in [(3000, 500), (200_000, 70_000), (70_000, 3000)]:
    for level in [0, 1, 4, 6, 9]:
      let data = mixed(rng.rand(150_000 .. 300_000))
      var places: seq[int]
      var place = 0
      while place < data.len:
        places.add place
        place += rng.rand(0 .. 60_000)
      for format in DeflateFormat:
        let want = data.flushedAt(places, format, level)
        for _ in 0 .. 1:
          let got = data.flushedAtRandom(places, format, level, rng, maxIn, maxOut)
          doAssert got == want,
            "cuts changed a flushed stream, " & $format & ", level " & $level & ", " &
              $maxIn & " in, " & $maxOut & " out"

proc checkFeedInAFlush() =
  let data = noise(120_000)
  let want = data.flushedAt([100_000], dfRaw, 6)

  # Six blocks wait when the flush begins, and none has room.
  proc begun(got: var seq[byte]): Deflater =
    result = initDeflater(dfRaw)
    var small: array[10, byte]
    for flushes in [false, true]:
      let r =
        if flushes:
          result.flush(small)
        else:
          result.feed(data.toOpenArray(0, 99_999), small)
      doAssert r.state == fsNeedOutput and r.used == 100_000
      got.add small

  var dst = newSeq[byte](200_000)

  block inputWaitsForTheFlush:
    var got: seq[byte]
    var s = begun(got)
    let rest = data[100_000 .. ^1]
    let early = s.feed(rest, dst.toOpenArray(0, 60_000), final = true)
    doAssert early.state == fsNeedOutput and early.consumed == 0,
      "`feed` took input in a flush"
    got.add dst.toOpenArray(0, early.written - 1)
    let last = s.feed(rest, dst, final = true)
    got.add dst.toOpenArray(0, last.written - 1)
    doAssert last.ok and got == want, "`feed` in a flush"

  block theEndInAFlush:
    # `final` comes with no input before the flush is through, and is not repeated.
    var got: seq[byte]
    var s = begun(got)
    doAssert s.feed([], dst.toOpenArray(0, -1), final = true).state == fsNeedOutput
    let last = s.flush(dst)
    got.add dst.toOpenArray(0, last.written - 1)
    doAssert last.ok and got == data[0 ..< 100_000].flushedAt([100_000], dfRaw, 6),
      "`final` in a flush"

  block flushAtTheEnd:
    # The stream is ending already: no marker, and nothing after `fsDone`.
    for level in [0, 6]:
      let whole = deflateRaw(data, level)
      var s = initDeflater(dfRaw, level)
      let first = s.feed(data, dst.toOpenArray(0, 9), final = true)
      doAssert first.state == fsNeedOutput and first.consumed == data.len
      var got = dst[0 ..< 10]
      let second = s.flush(dst.toOpenArray(0, 9))
      doAssert second.state == fsNeedOutput and second.written == 10
      got.add dst.toOpenArray(0, 9)
      let last = s.flush(dst)
      got.add dst.toOpenArray(0, last.written - 1)
      doAssert last.ok and got == whole, "a flush after `final`"
      let after = s.flush(dst)
      doAssert after.ok and after.written == 0 and after.used == data.len and
        after.total == whole.len, "a flush after `fsDone`"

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
  checkFlushPlaces()
  checkFlushRoom()
  checkFlushCuts()
  checkFeedInAFlush()

when isMainModule:
  main()
