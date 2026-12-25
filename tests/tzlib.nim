## All six Nim readers decode streams made by zlib. zlib reads each Nim writer's output to
## the exact end. Cut and changed streams of both writers get the same verdict from zlib
## and from us. For an accepted stream both readers match zlib's data and bytes used.
## The script marks refusal with `used` zero, including trailing bytes in exact mode.
## On refusal the growing reader must contain zlib's entire decoded prefix. The fixed
## reader matches that prefix up to its written length and may fall short on `isTooLong`.
## Nim writes requests, one Python process answers, and Nim compares the results.
## Without Python 3.8 or newer with zlib, skip locally and fail if CI is set.
## The gzip comparisons failed to compile without gunzip and gunzipInto.
## The writer comparison failed to compile without gzip and addGzip.
## Only this test caught rejecting smaller windows by changing (cmf shr 4) > 7 to != 7.
## Each reader's refused comparison failed when its first byte was changed on failure.
## The fixed comparison also failed when the reader reported one fewer byte on failure.
## Removing either gzip trailer check (CRC or length) let a bad Nim-written stream through.
## `writeBytes` of an empty blob failed under `nim asan` with
## "applying zero offset to null pointer".

import std/[assertions, os, osproc, random, streams, strutils, tempfiles]
import nimDeflate
import utils/longruns

type Sample = tuple[name: string, data: seq[byte]]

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

proc writeBlob(f: File, data: openArray[byte]) =
  for shift in countup(0, 24, 8):
    f.write char((data.len shr shift) and 255)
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
        var dst = newSeq[byte](size)
        let fixed = readFixed(stream, dst, window)
        doAssert fixed.status == isOk, label & " fixed " & $fixed.status
        doAssert fixed.used == stream.len and fixed.written == size and dst == input.data,
          label

func mutate(input: Sample): bool =
  input.name in ["tiny", "text", "zeros", "runs", "period 3"]

proc writeStreams(f: File, input: Sample) =
  f.write char(input.mutate)
  f.writeBlob(input.data)
  for level in 0 .. 9:
    for window in [15, -15, 31]:
      var bytes = @[42'u8]
      var text = "*"
      case window
      of -15:
        f.writeBlob(deflateRaw(input.data, level))
        bytes.addDeflateRaw(input.data, level)
        text.addDeflateRaw(input.data, level)
      of 15:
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

proc checkDamage(f: File, window: int, label: string) =
  for i in 0 ..< 10:
    let stream = f.readBlob()
    let used = f.readCount()
    let data = f.readBlob()
    # A changed match can expand beyond the original input size.
    let limit = max(data.len, 1024 * 1024)
    let decoded = readGrowing(stream, limit, window)
    let context = label & " mutation " & $i
    doAssert decoded.ok == (used != 0),
      context & " " & $decoded.status & " zlib used " & $used & " input " & $stream
    # zlib's data for a refused stream may be short, and a buffer of that size
    # is isTooLong, which hides a check the fixed reader skipped.
    var dst = newSeq[byte](decoded.data.len)
    let fixed = readFixed(stream, dst, window)
    doAssert fixed.ok == (used != 0),
      context & " fixed " & $fixed.status & " zlib used " & $used & " input " & $stream
    if decoded.ok:
      doAssert decoded.used == used and decoded.data == data,
        context & " input " & $stream
      doAssert fixed.used == used and fixed.written == data.len and dst == data, context
    else:
      # The script marks refusal with `used` zero, including trailing bytes in exact mode.
      # zlib loses the output of the call that raises. The growing reader compares the
      # entire prefix because its limit covers it. The fixed reader compares the overlap
      # and may fall short on `isTooLong`.
      doAssert decoded.data.len >= data.len and decoded.data[0 ..< data.len] == data,
        context & " " & $decoded.status & " prefix " & $data.len & " input " & $stream
      let n = min(fixed.written, data.len)
      doAssert n == data.len or fixed.status == isTooLong,
        context & " fixed " & $fixed.status & " wrote " & $n & " of " & $data.len &
          " prefix bytes"
      doAssert dst[0 ..< n] == data[0 ..< n],
        context & " fixed " & $fixed.status & " prefix " & $n & " input " & $stream

proc checkWritten(f: File, input: Sample, label: string) =
  for path in ["return", "append bytes", "append string"]:
    let used = f.readCount()
    let data = f.readBlob()
    doAssert used > 0 and data == input.data, label & " " & path

proc checkWriters(f: File, input: Sample) =
  for level in 0 .. 9:
    let label = input.name & " level " & $level
    for window in [15, -15, 31]:
      let format = label & " window " & $window
      f.checkWritten(input, format)
      if input.mutate:
        for writer in ["Nim", "zlib"]:
          f.checkDamage(window, format & " " & writer)

proc pythonCode(
    python: string, args: openArray[string]
): tuple[code: int, output: string] =
  let p = startProcess(python, args = args, options = {poStdErrToStdOut})
  let output = readAll(p.outputStream)
  result = (p.waitForExit(), output)
  p.close()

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
  for input in inputs:
    f.checkReaders(input)
    f.checkWriters(input)
  doAssert f.endOfFile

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
    run(exe)
  else:
    doAssert not existsEnv("CI"), "Python 3.8 or newer with zlib is required in CI"
    echo "Skipping tzlib because Python 3.8 or newer with zlib is unavailable"
