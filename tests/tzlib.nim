## All six whole-buffer readers, and `feed` in several cuts, decode streams made by zlib.
## zlib reads each Nim writer's output to the exact end, and after each `flush` of a
## `Deflater` it has all input before it. Cut and changed streams of both writers
## get the same verdict from zlib and from us. For an accepted stream every reader matches
## zlib's data and bytes used.
## The script marks refusal with `used` zero, including trailing bytes in exact mode.
## On refusal the growing reader must contain zlib's entire decoded prefix. The fixed
## reader matches that prefix up to its written length and may fall short on `isTooLong`.
## Nim writes requests, one Python process answers, and Nim compares the results.
## Without Python 3.8 or newer with zlib, skip locally and fail if CI is set.
## The gzip comparisons failed to compile without gunzip and gunzipInto.
## The writer comparison failed to compile without gzip and addGzip.
## Leaving out the trailer of a `Deflater`, or changing its last byte, failed
## "empty level 0 window 15 in pieces".
## A `flush` that did not end the block failed "tiny dfZlib level 0 flushed at 2: zlib
## decoded 0 bytes more". A marker that said it was the last block made zlib refuse the
## stream ("incorrect data check"). A flush with no marker passes here, since zlib then
## lacks only the last bits of the end mark; tdeflater.nim looks for the marker itself.
## Only this test caught rejecting smaller windows by changing (cmf shr 4) > 7 to != 7.
## Each reader's refused comparison failed when its first byte was changed on failure.
## The fixed comparison also failed when the reader reported one fewer byte on failure.
## Removing either gzip trailer check (CRC or length) let a bad Nim-written stream through.
## `feed` alone failed ("in pieces of ...") with a changed output byte, `used` moved by 3
## for a zlib trailer, or any zlib checksum accepted.
## Without an end for an empty header it "asked for input after final", and with `total`
## one too high it gave "total 1 after 0 bytes".
## `writeBytes` of an empty blob failed under `nim asan` with
## "applying zero offset to null pointer", and so did `readPieces` without `taken < stop`.
## Accepted means, for zlib and gzip, that the whole input is one stream and nothing is
## left over (the script checks that beside zlib). For raw Deflate the first stream is
## whole, and what follows is the caller's. Streams that only `checkReaders` or
## `checkFlushed` handles are not counted; those zlib made and we then changed are. The numbers belong to this zlib:
## another build may make other bytes. Counting one accepted stream as refused too failed
## "accepted 509 + refused 1863 = 2372, not all 2371".

import std/[assertions, os, osproc, random, sets, streams, strutils, tempfiles]
import nimDeflate
import utils/longruns

type
  Sample = tuple[name: string, data: seq[byte]]
  # One byte sequence is one input: writers repeat it, and a cut can match another.
  Judged = object
    compared, accepted, refused, changed: HashSet[seq[byte]]

const FlushLevels = [0, 1, 6, 9]

proc farNoise(distance, seed: int): seq[byte] =
  # The gap is zeros so the only long match is the repeated prefix, and a
  # search does not walk a chain of random bytes.
  var rng = initRand(seed)
  result = newSeq[byte](distance + 300)
  for i in 0 ..< 300:
    let b = byte(1 + rng.rand(254))
    result[i] = b
    result[distance + i] = b

proc samples(): seq[Sample] =
  result = @[]
  proc sample(name, s: string): Sample =
    (name, @(s.toOpenArrayByte(0, s.high)))

  result.add sample("empty", "")
  result.add sample("one", "\xff")
  result.add sample("tiny", "abcabc")
  result.add sample("text", repeat("A quick brown fox jumps over the lazy dog.\n", 40))
  var table = ""
  for i in 0 ..< 128:
    table.add $(i / 8) & "\t" & $(i * i / 16) & "\n"
  result.add sample("floats", table)
  var rng = initRand(1742)
  var noise = newString(4096)
  for c in noise.mitems:
    c = char(rng.rand(255))
  result.add sample("noise", noise)
  result.add sample("zeros", newString(1024))
  result.add sample("runs", repeat('a', 257) & repeat('b', 258) & repeat('c', 259))
  result.add sample("period 3", repeat("abc", 333))
  result.add sample("period 257", repeat(noise[0 .. 256], 9))
  result.add sample("distant repeat", noise & noise)
  result.add sample("several blocks", newString(200_000))
  # 30000 and 32768 use the last distance symbol; 32769 is past the window.
  result.add(("far 30000", farNoise(30000, 30000)))
  result.add(("far 32768", farNoise(32768, 32768)))
  result.add(("far 32769", farNoise(32769, 32769)))
  result.add(("motif behind a run", motifAfterRun(Window)))
  result.add(("run at a block's end", runAtBlockEnd(level = 1).data))

proc writeCount(f: File, count: int) =
  for shift in countup(0, 24, 8):
    f.write char((count shr shift) and 255)

proc writeBlob(f: File, data: openArray[byte]) =
  f.writeCount(data.len)
  if data.len > 0:
    doAssert f.writeBytes(data, 0, data.len) == data.len

proc readCount(f: File): int =
  result = 0
  for shift in countup(0, 24, 8):
    result = result or (f.readChar.ord shl shift)

proc readBlob(f: File): seq[byte] =
  let size = f.readCount()
  result = newSeq[byte](size)
  if size > 0:
    doAssert f.readBytes(result, 0, size) == size

proc readGrowing(stream: openArray[byte], limit, window: int): Inflated =
  if window == 31:
    result = gunzip(stream, limit)
  elif window < 0:
    result = inflateRaw(stream, limit)
  else:
    result = inflate(stream, limit)

proc readFixed(
    stream: openArray[byte], dst: var openArray[byte], window: int
): InflateResult =
  if window == 31:
    result = gunzipInto(stream, dst)
  elif window < 0:
    result = inflateRawInto(stream, dst)
  else:
    result = inflateInto(stream, dst)

proc readPieces(
    stream: openArray[byte], limit, window: int, piece, room: Positive
): Inflated =
  ## The stream through `feed`, `piece` bytes of input and `room` bytes of output at a
  ## time. `final` comes with the last piece.
  let format =
    if window == 31:
      dfGzip
    elif window < 0:
      dfRaw
    else:
      dfZlib
  var s = initInflater(format, limit)
  var dst = newSeq[byte](room)
  var data: seq[byte] = @[]
  var taken = 0
  var stop = min(piece, stream.len)
  var r = FeedResult(state: fsNeedInput)
  while r.state != fsDone:
    let final = stop == stream.len
    if taken < stop:
      r = s.feed(stream.toOpenArray(taken, stop - 1), dst, final)
    else: # an empty stream may have no storage to take a view of
      r = s.feed([], dst, final)
    taken += r.consumed
    if r.written > 0:
      let before = data.len
      data.setLen(before + r.written)
      copyMem(addr data[before], addr dst[0], r.written)
    doAssert r.total == data.len, "total " & $r.total & " after " & $data.len & " bytes"
    if r.state == fsNeedInput:
      doAssert taken < stream.len, "feed asked for input after final"
      stop = min(taken + piece, stream.len)
  result = Inflated(status: r.status, data: data, used: int(r.used))

iterator inPieces(
    stream: openArray[byte], limit, size, window: int
): (string, Inflated) =
  ## Every stream in thirds, with room for a fifth of its `size` bytes. A short one also
  ## a byte of input at a time, and in small pieces that are no fraction of it.
  var cuts = @[(stream.len div 3 + 1, size div 5 + 1)]
  if stream.len + size <= 4096:
    cuts.add [(1, 4096), (7, 61)]
  for (piece, room) in cuts:
    yield (
      " in pieces of " & $piece & " into " & $room,
      readPieces(stream, limit, window, piece, room),
    )

proc checkReaders(f: File, input: Sample) =
  const Windows = [9, -9, 10, -10, 11, -11, 12, -12, 13, -13, 14, -14, 15, -15, 31]
  for level in 0 .. 9:
    for strategy in ["default", "filtered", "Huffman", "RLE", "fixed"]:
      for window in Windows:
        let label =
          input.name & " level " & $level & " " & strategy & " window " & $window
        let stream = f.readBlob()
        let size = input.data.len
        let grown = readGrowing(stream, size, window)
        doAssert grown.status == isOk, label & " growing " & $grown.status
        doAssert grown.used == stream.len and grown.data == input.data, label
        for (cuts, read) in inPieces(stream, size, size, window):
          doAssert read.status == isOk, label & cuts & " " & $read.status
          doAssert read.used == stream.len and read.data == input.data, label & cuts
        var dst = newSeq[byte](size)
        let fixed = readFixed(stream, dst, window)
        doAssert fixed.status == isOk, label & " fixed " & $fixed.status
        doAssert fixed.used == stream.len and fixed.written == size and dst == input.data,
          label

func mutate(input: Sample): bool =
  input.name in ["tiny", "text", "zeros", "runs", "period 3"]

proc deflateInPieces(
    data: openArray[byte], format: DeflateFormat, level: int
): seq[byte] =
  ## What a `Deflater` writes for `data`, given and taken a buffer at a time.
  result = @[]
  var s = initDeflater(format, level)
  var dst: array[4096, byte]
  var pos = 0
  var state = fsNeedInput
  while state != fsDone:
    let stop = min(pos + 10_000, data.len)
    # A slice of an empty source would compute an address from nil.
    let r =
      if pos < stop:
        s.feed(data.toOpenArray(pos, stop - 1), dst, final = stop == data.len)
      else:
        s.feed([], dst, final = true)
    result.add dst.toOpenArray(0, r.written - 1)
    pos += r.consumed
    state = r.state

func flushPlaces(size: int): array[5, int] =
  ## At the start, twice in one place, and right before the end.
  [0, size div 3, size div 3, size div 2, size]

proc deflateParts(
    data: openArray[byte], format: DeflateFormat, level: int
): seq[seq[byte]] =
  ## What a `Deflater` gives up to each flush, and then up to the end.
  result = @[]
  var s = initDeflater(format, level)
  var dst = newSeq[byte](2 * data.len + 200)
  var pos = 0
  for place in flushPlaces(data.len):
    let r = s.feed(data.toOpenArray(pos, place - 1), dst)
    var part = dst[0 ..< r.written]
    doAssert r.state == fsNeedInput
    let flushed = s.flush(dst)
    doAssert flushed.state == fsNeedInput
    part.add dst.toOpenArray(0, flushed.written - 1)
    result.add part
    pos = place
  let r = s.feed([], dst, final = true)
  doAssert r.ok
  result.add dst[0 ..< r.written]

proc writeFlushed(f: File, input: Sample) =
  for level in FlushLevels:
    for format in [dfZlib, dfRaw, dfGzip]:
      let parts = input.data.deflateParts(format, level)
      f.writeCount(parts.len)
      for part in parts:
        f.writeBlob(part)

proc writeStreams(f: File, input: Sample) =
  f.write char(input.mutate)
  f.writeBlob(input.data)
  for level in 0 .. 9:
    for window in [15, -15, 31]:
      var bytes = @[42'u8]
      var text = "*"
      var format = dfGzip
      case window
      of -15:
        format = dfRaw
        f.writeBlob(deflateRaw(input.data, level))
        bytes.addDeflateRaw(input.data, level)
        text.addDeflateRaw(input.data, level)
      of 15:
        format = dfZlib
        f.writeBlob(deflate(input.data, level))
        bytes.addDeflate(input.data, level)
        text.addDeflate(input.data, level)
      else:
        f.writeBlob(gzip(input.data, level))
        bytes.addGzip(input.data, level)
        text.addGzip(input.data, level)
      doAssert bytes[0] == 42 and text[0] == '*'
      f.writeBlob(bytes.toOpenArray(1, bytes.high))
      f.writeBlob(text.toOpenArrayByte(1, text.high))
      f.writeBlob(input.data.deflateInPieces(format, level))
  if input.mutate:
    f.writeFlushed(input)

proc checkGrown(
    decoded: Inflated, used: int, data, stream: openArray[byte], context: string
) =
  ## A reader whose limit covers all output, against zlib's `used` and `data`.
  # The script marks refusal with `used` zero, including trailing bytes in exact mode.
  doAssert decoded.ok == (used != 0),
    context & " " & $decoded.status & " zlib used " & $used & " input " & $stream
  if decoded.ok:
    doAssert decoded.used == used and decoded.data == data,
      context & " input " & $stream
  else:
    # zlib loses the output of the call that raises.
    doAssert decoded.data.len >= data.len and decoded.data[0 ..< data.len] == data,
      context & " " & $decoded.status & " prefix " & $data.len & " input " & $stream

proc countInput(judged: var Judged, stream: seq[byte], ok, changed: bool) =
  judged.compared.incl stream
  if ok:
    judged.accepted.incl stream
  else:
    judged.refused.incl stream
  if changed:
    judged.changed.incl stream

proc checkDamage(f: File, window: int, label: string, judged: var Judged) =
  for i in 0 ..< 10:
    let stream = f.readBlob()
    let used = f.readCount()
    let data = f.readBlob()
    # A changed match can expand beyond the original input size.
    let limit = max(data.len, 1024 * 1024)
    let decoded = readGrowing(stream, limit, window)
    let context = label & " mutation " & $i
    checkGrown(decoded, used, data, stream, context)
    for (cuts, read) in inPieces(stream, limit, data.len, window):
      checkGrown(read, used, data, stream, context & cuts)
    # zlib's data for a refused stream may be short, and a buffer of that size
    # is isTooLong, which hides a check the fixed reader skipped.
    var dst = newSeq[byte](decoded.data.len)
    let fixed = readFixed(stream, dst, window)
    doAssert fixed.ok == (used != 0),
      context & " fixed " & $fixed.status & " zlib used " & $used & " input " & $stream
    if decoded.ok:
      doAssert fixed.used == used and fixed.written == data.len and dst == data, context
    else:
      # The fixed reader compares the overlap and may fall short on `isTooLong`.
      let n = min(fixed.written, data.len)
      doAssert n == data.len or fixed.status == isTooLong,
        context & " fixed " & $fixed.status & " wrote " & $n & " of " & $data.len &
          " prefix bytes"
      doAssert dst[0 ..< n] == data[0 ..< n],
        context & " fixed " & $fixed.status & " prefix " & $n & " input " & $stream
    countInput(judged, stream, used != 0, changed = true)

proc checkWritten(
    f: File, input: Sample, window: int, label: string, judged: var Judged
) =
  for path in ["return", "append bytes", "append string", "in pieces"]:
    let stream = f.readBlob()
    let used = f.readCount()
    let data = f.readBlob()
    doAssert used > 0 and data == input.data, label & " " & path
    for (cuts, read) in inPieces(stream, data.len, data.len, window):
      doAssert read.ok and read.used == used and read.data == data,
        label & " " & path & cuts & " " & $read.status
    countInput(judged, stream, ok = true, changed = false)

proc checkFlushed(f: File, input: Sample) =
  ## After each flush zlib has decoded all input before it.
  for level in FlushLevels:
    for format in [dfZlib, dfRaw, dfGzip]:
      let label = input.name & " " & $format & " level " & $level & " flushed at "
      var pos = 0
      for place in flushPlaces(input.data.len):
        let data = f.readBlob()
        doAssert data == input.data[pos ..< place],
          label & $place & ": zlib decoded " & $data.len & " bytes more"
        pos = place
      doAssert f.readBlob().len == 0, label & "the end: data after the last flush"
      doAssert f.readCount() == 1, label & "the end: zlib did not stop there"

proc checkWriters(f: File, input: Sample, judged: var Judged) =
  for level in 0 .. 9:
    let label = input.name & " level " & $level
    for window in [15, -15, 31]:
      let format = label & " window " & $window
      f.checkWritten(input, window, format, judged)
      if input.mutate:
        for writer in ["Nim", "zlib"]:
          f.checkDamage(window, format & " " & writer, judged)
  if input.mutate:
    f.checkFlushed(input)

proc pythonCode(
    python: string, args: openArray[string]
): tuple[code: int, output: string] =
  let p = startProcess(python, args = args, options = {poStdErrToStdOut})
  # A pipe may hand over only what has arrived so far, so read until nothing comes.
  while true:
    let part = p.outputStream.readStr(4096)
    if part.len == 0:
      break
    result.output.add part
  result.code = p.waitForExit()
  p.close()

proc checkPipedOutput(python: string) =
  # The program pauses between its two writes. A reader that stops at the first
  # short read keeps only "first", as Windows pipes do when the output is not
  # all there yet. On POSIX `readAll` passes too: only Windows shows the fault.
  const Script =
    "import sys, time; sys.stdout.write('first\\n'); sys.stdout.flush(); " &
    "time.sleep(0.5); sys.stdout.write('second\\n')"
  let ran = pythonCode(python, ["-I", "-c", Script])
  doAssert ran.output.splitWhitespace() == @["first", "second"],
    "helper output was cut: " & ran.output

proc run(python: string) =
  let dir = createTempDir("tzlib-", "")
  defer:
    removeDir(dir)
  let requests = dir / "requests"
  let answers = dir / "answers"
  let inputs = samples()
  block:
    let f = open(requests, fmWrite)
    defer:
      f.close()
    for input in inputs:
      f.writeStreams(input)

  let script = currentSourcePath.parentDir / "utils" / "zlibcheck.py"
  let ran = pythonCode(python, ["-I", script, requests, answers])
  doAssert ran.code == 0, "zlib helper failed:\n" & ran.output
  let f = open(answers, fmRead)
  defer:
    f.close()
  var judged = Judged()
  for input in inputs:
    f.checkReaders(input)
    f.checkWriters(input, judged)
  doAssert f.endOfFile
  let all = judged.compared.len
  let accepted = judged.accepted.len
  let refused = judged.refused.len
  # One input in both totals, or in neither, makes the two sums disagree.
  doAssert accepted + refused == all,
    "accepted " & $accepted & " + refused " & $refused & " = " & $(accepted + refused) &
      ", not all " & $all
  # A verdict that differs fails an assertion above, so none did if this line is reached.
  echo "nimDeflate and zlib ",
    ran.output.strip(),
    " agree on all ",
    all,
    " inputs: ",
    accepted,
    " accepted, ",
    refused,
    " refused; ",
    judged.changed.len,
    " were changed or cut on purpose"

block zlib:
  const Python = when defined(windows): "python" else: "python3"
  const Probe = "import sys, zlib; sys.exit(sys.version_info < (3, 8))"
  let exe = findExe(Python)
  var ready = false
  if exe.len > 0:
    try:
      ready = pythonCode(exe, ["-I", "-c", Probe]).code == 0
    except OSError:
      discard # A launcher on PATH may have no interpreter behind it.
  if ready:
    checkPipedOutput(exe)
    run(exe)
  else:
    doAssert not existsEnv("CI"), "Python 3.8 or newer with zlib is required in CI"
    echo "Skipping tzlib because Python 3.8 or newer with zlib is unavailable"
