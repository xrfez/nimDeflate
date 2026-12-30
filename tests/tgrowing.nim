## Bounded output for raw Deflate and zlib, including partial blocks and matches.
## Seen to fail with growth unclamped, the final trim omitted, a partial match
## discarded, the stored length trusted or the wrong end reported, a negative
## limit let through, and the checksum and trailing-byte checks skipped.
## It also failed without `Inflated`, with unnecessary growth, without match
## growth, and with stored copies allowed past their input, output, or declared
## length, or attempted when empty.
## Keeping `isTruncated` for a cut checksum failed with the complete output.
## Returning false from `ok` failed for a complete empty stream.
## Hinted calls failed to compile before sizeHint was added. Ignoring the hint,
## dropping either cap, letting setLen double past the limit or keeping an
## oversized buffer failed capacity checks. A negative allocation failed too.
## Asking for a literal's room before the output is full failed "first growth step
## lost, capacity 64". Setting `LiteralRoom` to 1 kept capacity 64 for 64 literals, not 128.
## removed the last byte of `copyMem` in `resized`:
## tgrowing failed with "lost a byte in the last growth"
## removed `if written > 0`: tgrowing failed with
## "index out of bounds, the container is empty [IndexDefect]"
## removed `doAssert written <= min(data.len, size)`:
## tgrowing failed with "expected raising 'AssertionDefect', instead nothing was raised"
## In `storedRun` and its call, removed one at a time: the final flag of the first or of
## a later block, the header's length check, the type, the complement and each `min`
## with the input left. `storedRuns` failed for each: a capacity over the output's
## size, or an IndexDefect for the cut header. Growing by one block at a time failed there too.
## Walking the run for every block failed "walked the run again for each block".
## Changing the type mask 6 to 4 failed "fixed block after the run: capacity 248 for
## 200 bytes", and to 2 "dynamic block after the run: capacity 250 for 200 bytes".
## removed `result < room`: "room 0: counted 100".
## A temporary argument of `resized` leaked under `nim asan` (LeakSanitizer:
## 22 bytes in 2 objects). A Defect ends the program, so only this test can catch it.

import std/[assertions, sequtils, times]
import nimDeflate
from nimDeflate/inflate {.all.} import resized, storedRun
import utils/deflatewrite

proc growing(src: openArray[byte], limit: int, raw: bool): Inflated {.raises: [].} =
  if raw:
    result = inflateRaw(src, limit)
  else:
    result = inflate(src, limit)

proc hinted(src: openArray[byte], limit: int, raw: bool, hint: int): Inflated =
  if raw:
    result = inflateRaw(src, limit, sizeHint = hint)
  else:
    result = inflate(src, limit, sizeHint = hint)

proc checkHints(src: openArray[byte], limit: int, raw: bool) =
  let expected = growing(src, limit, raw)
  let n = expected.data.len
  for hint in [0, -1, int.low, n div 2, n, n + 1, 3 * n + 1, int.high]:
    let got = hinted(src, limit, raw, hint)
    doAssert got == expected, "hint changed status, data or used"
    doAssert got.data.capacity <= 2 * n, "kept oversized buffer"
    if hint <= 0:
      doAssert got.data.capacity == expected.data.capacity,
        "nonpositive hint changed growth"

proc main*() =
  block broken_length:
    # No decoder asks for this, so the private proc is called directly.
    # A temporary argument is not destroyed when the assert raises.
    let data = @[1'u8, 2, 3]
    for (written, size) in [(4, 8), (3, 2)]: # over the data, over the new size
      doAssertRaises AssertionDefect:
        discard resized(data, written, size)
  block first_step:
    # 64 literals, no hint, limit 512: 128 is asked for and that capacity is kept.
    var tokens = newSeq[Token](64)
    var want = newSeq[byte](64)
    for i in 0 ..< 64:
      tokens[i] = Token(value: i)
      want[i] = byte(i)
    var w = BitWriter()
    w.putFixed(tokens, true)
    let got = growing(w.finish(), 512, true)
    doAssert got.status == isOk and got.data == want, "64 literals"
    when not defined(gcRefc): # refc rounds a capacity its own way
      doAssert got.data.capacity == 128,
        "first growth step lost, capacity " & $got.data.capacity
  block lastGrowth:
    # The limit is less than a doubling away when the buffer fills. No byte is
    # zero, so one left behind by the copy shows.
    var distinct100 = newSeq[byte](100)
    for i in 0 ..< distinct100.len:
      distinct100[i] = byte(i + 1)
    let twice = distinct100 & distinct100
    var w = BitWriter()
    w.putStored(distinct100, false)
    w.putStored(distinct100, true)
    let literals = toSeq(1'u8 .. 200'u8)
    for (stream, want) in [
      (deflateFixed(literals), literals),
      (deflateFixed(twice), twice),
      (w.finish(), twice),
    ]:
      for limit in [150, 200]:
        for raw in [true, false]:
          let src =
            if raw:
              stream
            else:
              zlibWrap(stream, want)
          let got = growing(src, limit, raw)
          doAssert got.data == want[0 ..< limit], "lost a byte in the last growth"
    for limit in [150, 200]:
      doAssert gunzip(gzip(twice), limit).data == twice[0 ..< limit],
        "lost a byte in the last growth of gunzip"
  block storedRuns:
    # The first growth makes room for the whole run of stored blocks, and for nothing
    # that is not there or not part of the run. The decoy after each run would
    # raise the capacity from 200 if it were counted.
    let bytes = toSeq(1'u8 .. 100'u8)
    let decoy = @[1'u8, 50, 0, 205, 255] & bytes[0 ..< 50]
    var open, closed, single = BitWriter()
    single.putStored(bytes, true)
    for final in [false, true]:
      open.putStored(bytes, false)
      closed.putStored(bytes, final)
    let run = open.finish()
    let whole = closed.finish()
    for (name, stream, limit, status, size) in [
      ("complete", whole, int.high, isOk, 200),
      ("bytes after the final block", whole & decoy, int.high, isOk, 200),
      ("bytes after a single block", single.finish() & decoy, int.high, isOk, 100),
      ("limit", whole, 150, isTooLong, 150),
      ("reserved type", run & @[6'u8] & decoy[1 .. ^1], int.high, isBadBlockType, 200),
      (
        "fixed block after the run",
        run & @[3'u8, 48, 0, 207, 255] & bytes[0 ..< 48],
        int.high,
        isOk,
        200,
      ),
      (
        "dynamic block after the run",
        run & @[5'u8, 50, 0, 205, 255] & bytes[0 ..< 50],
        int.high,
        isBadTable,
        200,
      ),
      ("bad complement", run & @[1'u8, 50, 0, 0, 0] & decoy, int.high, isBadStored, 200),
      ("cut header", run & @[1'u8, 50, 0, 205], int.high, isTruncated, 200),
      # small claims: the final trim would hide the room kept for a large one
      ("claimed length", run & @[1'u8, 50, 0, 205, 255, 7], int.high, isTruncated, 201),
      ("claimed first length", run[0 ..< 65], int.high, isTruncated, 60),
    ]:
      let got = inflateRaw(stream, limit)
      doAssert got.status == status, name & " gave " & $got.status
      doAssert got.data.len == size, name & " gave " & $got.data.len & " bytes"
      doAssert got.data.capacity == size,
        name & ": capacity " & $got.data.capacity & " for " & $size & " bytes"
    let twice = bytes & bytes
    doAssert inflate(zlibWrap(whole, twice), int.high).data.capacity == 200, "inflate"
    doAssert gunzip(gzip(twice, 0), int.high).data.capacity == 200, "gunzip"
  block storedRunStopsAtRoom:
    # Capacities cannot show this: `grow` stops at the limit however long the run is.
    var w = BitWriter()
    for i in 1 .. 100:
      w.putStored([7'u8], i == 100)
    let stream = w.finish()
    for (room, counted) in [(0, 1), (1, 1), (2, 2), (99, 99), (int.high, 100)]:
      let got = storedRun(stream, 5, 1, room, false)
      doAssert got == counted, "room " & $room & ": counted " & $got
  block tinyStoredBlocks:
    # The run is walked when the output has to grow, not once for each block: that
    # takes seconds of processor time here, and one walk about a millisecond.
    const Blocks = 40_000
    var w = BitWriter()
    for i in 1 .. Blocks:
      w.putStored([7'u8], i == Blocks)
    let stream = w.finish()
    let start = cpuTime()
    let got = inflateRaw(stream, int.high)
    let seconds = cpuTime() - start
    doAssert got.ok and got.data.len == Blocks, "tiny stored blocks"
    doAssert seconds < 1.0, "walked the run again for each block"
  let data = repeat(@[97'u8, 98, 99], 4).concat()
  for raw in [true, false]:
    block reservation:
      let src =
        if raw:
          deflateFixed(data)
        else:
          zlibFixed(data)
      when not defined(gcRefc): # refc rounds a capacity its own way
        doAssert hinted(src, 100, raw, data.len + 1).data.capacity == data.len + 1,
          "initial reservation ignored"
      doAssert hinted(src, 10, raw, 15).data.capacity == 10, "hint exceeded limit"
      doAssert hinted(src, 10, raw, 9).data.capacity == 10, "growth exceeded limit"

    block bomb:
      # A dynamic block expanding to one MiB of zeros.
      let stream =
        @[0xed'u8, 0xc1, 0x31, 1, 0, 0, 0, 0xc2, 0xa0, 0xf5, 0x4f, 0x6d, 8, 0x5f, 0xa0] &
        repeat(0'u8, 1016) & @[0x3e'u8, 3]
      let zeros = newSeq[byte](1 shl 20)
      let src =
        if raw:
          stream
        else:
          zlibWrap(stream, zeros)
      doAssert zeros.len >= 1000 * src.len
      # Close enough to the expansion bound that the initial capacity survives trimming.
      when not defined(gcRefc): # refc rounds a capacity its own way
        doAssert hinted(src, int.high, raw, 2_000_000).data.capacity == src.len * 1032,
          "hint exceeded expansion bound"
      doAssert hinted(src, int.high, raw, zeros.len - 1).data.capacity <= src.len * 1032,
        "growth exceeded expansion bound"
      checkHints(src, int.high, raw)
      checkHints(src, 4097, raw)
      let full = growing(src, int.high, raw)
      doAssert full.status == isOk and full.data == zeros
      for limit in [1024, 4097, 65_537, zeros.len - 1]:
        let part = growing(src, limit, raw)
        doAssert part.status == isTooLong and part.data.len == limit,
          "bomb passed limit"
        doAssert part.data.capacity <= 2 * limit, "bomb holds too much memory"
        doAssert part.data == zeros[0 ..< limit]

    block hintLimits:
      let src =
        if raw:
          deflateFixed(data)
        else:
          zlibFixed(data)
      checkHints(src, -1, raw)
      checkHints(src, 0, raw)
      checkHints(src, 10, raw)
      checkHints(src, 100, raw)

    block empty:
      doAssert growing([], 0, raw).status == isTruncated
      checkHints([], int.high, raw)
      for stream in [deflateStored([]), deflateFixed([]), deflateDynamic([])]:
        let src =
          if raw:
            stream
          else:
            zlibWrap(stream, [])
        let zero = growing(src, 0, raw)
        checkHints(src, int.high, raw)
        doAssert zero.ok and zero.data.len == 0 and zero.used == src.len,
          "ok must accept a complete empty stream"

    block small:
      let literals = @[1'u8, 2, 3, 4, 5, 6]
      let src =
        if raw:
          deflateFixed(literals)
        else:
          zlibFixed(literals)
      let tiny = growing(src, int.high, raw)
      doAssert hinted(src, int.high, raw, literals.len).data.capacity == literals.len,
        "exact hint ignored"
      checkHints(src, int.high, raw)
      doAssert tiny.data == literals and tiny.status == isOk, "lost literals"
      doAssert tiny.data.capacity <= 2 * literals.len, "excess literal capacity"

    block limits:
      for stream in [deflateFixed(data), deflateDynamic(data), deflateStored(data)]:
        let src =
          if raw:
            stream
          else:
            zlibWrap(stream, data)
        for limit in -1 ..< data.len:
          let short = growing(src, limit, raw)
          doAssert short.status == isTooLong,
            "limit " & $limit & " gave " & $short.status
          doAssert short.data == data[0 ..< max(0, limit)],
            "lost bytes before the limit"
        for limit in [data.len, data.len + 1, int.high]:
          let full = growing(src, limit, raw)
          doAssert full.status == isOk, "limit " & $limit & " gave " & $full.status
          doAssert full.data == data and full.used == src.len
          doAssert full.data.capacity <= 2 * data.len, "excess capacity on short stream"
        let padded = growing(src & @[0'u8], 100, raw)
        doAssert padded.status == (if raw: isOk else: isTrailing),
          "trailing byte missed"
        doAssert padded.data == data and padded.used == src.len

    block everyCut:
      for stream in [deflateStored(data), deflateFixed(data), deflateDynamic(data)]:
        let src =
          if raw:
            stream
          else:
            zlibWrap(stream, data)
        let blockEnd =
          if raw:
            src.len
          else:
            src.len - 4
        for size in 0 ..< blockEnd:
          let cut = src[0 ..< size]
          let part = growing(cut, int.high, raw)
          checkHints(cut, int.high, raw)
          doAssert part.status == isTruncated,
            "cut at " & $size & " gave " & $part.status
          if (stream[0] and 6) == 0:
            # Five stored header bytes, plus the two zlib header bytes if present.
            let count = clamp(size - (if raw: 5 else: 7), 0, data.len)
            doAssert part.data == data[0 ..< count], "lost stored bytes"
          else:
            var dst = newSeq[byte](data.len)
            let fixed =
              if raw:
                inflateRawInto(cut, dst)
              else:
                inflateInto(cut, dst)
            doAssert part.data == dst[0 ..< fixed.written], "lost coded bytes"
            doAssert part.used == fixed.used

    block storedClaim:
      let header = @[1'u8, 255, 255, 0, 0]
      let cut = (if raw: header else: @[0x78'u8, 0x9C] & header) & data
      for limit in [data.len - 1, data.len, int.high]:
        let part = growing(cut, limit, raw)
        let count = min(limit, data.len)
        let expected = if limit < data.len: isTooLong else: isTruncated
        doAssert part.status == expected,
          "stored limit " & $limit & " gave " & $part.status
        doAssert part.data == data[0 ..< count] and
          part.used == cut.len - data.len + count
        doAssert part.data.capacity <= 2 * count, "believed the stored length"

    block damaged:
      var w = BitWriter()
      w.putStored(data, false)
      w.put(7, 3) # reserved block type
      let stream = w.finish()
      let src =
        if raw:
          stream
        else:
          zlibWrap(stream, data)
      let bad = growing(src, int.high, raw)
      checkHints(src, int.high, raw)
      doAssert bad.status == isBadBlockType and bad.data == data,
        "lost block before damage"

  block checksum:
    var z = zlibDynamic(data)
    z[^1] = z[^1] xor 1
    let wrong = inflate(z, int.high)
    checkHints(z, int.high, false)
    doAssert wrong.status == isBadChecksum and wrong.data == data,
      "wrong checksum or lost bytes"
    doAssert wrong.used == z.len - 4
    for output in [newSeq[byte](), data]:
      for stream in [zlibStored(output), zlibFixed(output), zlibDynamic(output)]:
        let blockEnd = stream.len - 4
        for size in blockEnd ..< stream.len:
          checkHints(stream.toOpenArray(0, size - 1), 100, false)
          for limit in [output.len, output.len + 1, 100]:
            let missing = inflate(stream.toOpenArray(0, size - 1), limit)
            doAssert missing.status == isNoChecksum,
              "cut checksum gave " & $missing.status
            doAssert not missing.ok and missing.data == output and
              missing.used == blockEnd
          if output.len > 0:
            doAssert inflate(stream.toOpenArray(0, size - 1), output.len - 1).status ==
              isTooLong
    doAssert inflate([0'u8, 0], 100).status == isBadHeader
    checkHints([0'u8, 0], int.high, false)

when isMainModule:
  main()
