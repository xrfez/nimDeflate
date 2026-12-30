## `flush` of a `Deflater`. With flushes in it the stream must bring a reader all input up
## to each one, and its bytes must not depend on how input and output are cut.
##
## Seen to fail:
## In src/nimDeflate/private/deflatekernel.nim, counting the bytes of flushed blocks of one
## or two bytes as indexed failed "a repeat of short blocks was not found".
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

import std/[assertions, random]
import nimDeflate
from nimDeflate/private/deflatekernel import Window
import utils/[bytefixtures, wholestream]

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
  checkFlushPlaces()
  checkFlushRoom()
  checkFlushCuts()
  checkFeedInAFlush()

when isMainModule:
  main()
