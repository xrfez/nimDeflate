## Compares this library with Python's zlib, both ways. Nim writes a file of
## requests, one Python process answers, and Nim compares. Python 3.8 or newer
## is needed.
## Seen to catch: a 9-bit window the growing decoder accepted; Flags[6] cleared
## or set to 94; a cut stream treated as finished; a byte after a zlib stream
## once isTrailing is gone; an empty read into an empty sequence; a missing
## interpreter, including the Windows Store stub, skipped when CI is set; a
## distance base of 24578 on a match 30000 or 32768 back, and a window of
## 32769; an Adler-32 check skipped on the fixed buffer; an incomplete literal
## or distance set accepted by build.

import std/[assertions, os, osproc, random, streams, strutils, tempfiles]
import nimDeflate
import utils/deflatewrite

type
  Sample = tuple[name: string, data: seq[byte]]
  Case = object
    name: string
    raw: bool
    stream: seq[byte]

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

proc writeBlob(f: File, data: openArray[byte]) =
  for shift in countup(0, 24, 8):
    f.write char((data.len shr shift) and 255)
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

proc checkReaders(f: File, input: Sample) =
  for level in 0 .. 9:
    for strategy in ["default", "filtered", "Huffman", "RLE", "fixed"]:
      for bits in 9 .. 15:
        for raw in [false, true]:
          let label =
            input.name & " level " & $level & " " & strategy & " window " & $bits &
            " raw=" & $raw
          let stream = f.readBlob()
          let size = input.data.len
          let grown =
            if raw:
              inflateRaw(stream, size)
            else:
              inflate(stream, size)
          doAssert grown.status == isOk, label & " growing " & $grown.status
          doAssert grown.used == stream.len and grown.data == input.data, label
          var dst = newSeq[byte](size)
          let fixed =
            if raw:
              inflateRawInto(stream, dst)
            else:
              inflateInto(stream, dst)
          doAssert fixed.status == isOk, label & " fixed " & $fixed.status
          doAssert fixed.used == stream.len and fixed.written == size and
            dst == input.data, label

func mutate(input: Sample): bool =
  input.name in ["tiny", "text", "zeros", "runs", "period 3"]

proc writeStreams(f: File, input: Sample, flags: var seq[byte]) =
  f.write char(input.mutate)
  f.writeBlob(input.data)
  for level in 0 .. 9:
    for raw in [false, true]:
      var bytes = @[42'u8]
      var text = "*"
      if raw:
        f.writeBlob(deflateRaw(input.data, level))
        bytes.addDeflateRaw(input.data, level)
        text.addDeflateRaw(input.data, level)
      else:
        let wrapped = deflate(input.data, level)
        f.writeBlob(wrapped)
        bytes.addDeflate(input.data, level)
        text.addDeflate(input.data, level)
        flags.add wrapped[1]
        flags.add bytes[2]
        flags.add text[2].byte
      doAssert bytes[0] == 42 and text[0] == '*'
      f.writeBlob(bytes.toOpenArray(1, bytes.high))
      f.writeBlob(text.toOpenArrayByte(1, text.high))

proc checkDamage(f: File, raw: bool, label: string) =
  for writer in ["Nim", "zlib"]:
    for i in 0 ..< 10:
      let stream = f.readBlob()
      let used = f.readCount()
      let data = f.readBlob()
      # A changed match can expand beyond the original input size.
      let limit = max(data.len, 1024 * 1024)
      let decoded =
        if raw:
          inflateRaw(stream, limit)
        else:
          inflate(stream, limit)
      let context = label & " " & writer & " mutation " & $i
      doAssert decoded.ok == (used != 0),
        context & " " & $decoded.status & " zlib used " & $used & " input " & $stream
      # zlib answers with an empty blob when it refuses, so a buffer of that
      # size is isTooLong and hides a check the fixed reader skipped.
      var dst = newSeq[byte](decoded.data.len)
      let fixed =
        if raw:
          inflateRawInto(stream, dst)
        else:
          inflateInto(stream, dst)
      doAssert fixed.ok == (used != 0),
        context & " fixed " & $fixed.status & " zlib used " & $used & " input " & $stream
      if decoded.ok:
        doAssert decoded.used == used and decoded.data == data,
          context & " input " & $stream
        doAssert fixed.used == used and fixed.written == data.len and dst == data,
          context

proc checkWriters(f: File, input: Sample, flags: seq[byte], flagAt: var int) =
  var expect: array[10, byte]
  doAssert f.readBytes(expect, 0, 10) == 10, input.name & " level flags"
  for level in 0 .. 9:
    for raw in [false, true]:
      let label = input.name & " level " & $level & " raw=" & $raw
      for path in ["return", "append bytes", "append string"]:
        let used = f.readCount()
        let data = f.readBlob()
        doAssert used > 0 and data == input.data, label & " " & path
        if not raw:
          let got = flags[flagAt].int
          inc flagAt
          doAssert got == expect[level].int,
            label & " " & path & " flag " & $got & " zlib " & $expect[level].int
      if input.mutate:
        f.checkDamage(raw, label)

proc asBytes(s: string): seq[byte] =
  result = newSeq[byte](s.len)
  for i, c in s:
    result[i] = c.byte

proc litSet(n: int, special: openArray[(int, int)]): seq[int] =
  result = newSeq[int](n)
  for (sym, length) in special:
    result[sym] = length

proc dynamicBlock(lit, dist: openArray[int]): BitWriter =
  # Lengths 0..15 are 4-bit canonical codes, so a length is written as itself.
  result.put(1, 1)
  result.put(2, 2)
  result.put(lit.len - 257, 5)
  result.put(dist.len - 1, 5)
  result.put(15, 4)
  for sym in [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]:
    result.put(if sym < 16: 4 else: 0, 3)
  for length in lit:
    result.putCode(length, 4)
  for length in dist:
    result.putCode(length, 4)

proc wrapped(w: var BitWriter, data: string): seq[byte] =
  result = zlibWrap(w.finish(), asBytes(data))

proc codeLengths(name: string, lens: openArray[int]): Case =
  var w = BitWriter()
  w.put(1, 1)
  w.put(2, 2)
  w.put(0, 5)
  w.put(0, 5)
  w.put(lens.len - 4, 4)
  for length in lens:
    w.put(length, 3)
  w.put(0, 32)
  result = Case(name: name, raw: false, stream: zlibWrap(w.finish(), asBytes("")))

proc badCodeSets(): seq[Case] =
  result = @[]
  var w = dynamicBlock(litSet(257, [(97, 2), (256, 2)]), [0])
  w.putCode(0, 2)
  w.putCode(1, 2)
  result.add Case(name: "incomplete literal", raw: false, stream: w.wrapped("a"))
  w = dynamicBlock(litSet(257, [(0, 1), (1, 1), (256, 1)]), [0])
  w.put(0, 16)
  result.add Case(name: "over-subscribed literal", raw: false, stream: w.wrapped(""))
  w = dynamicBlock(litSet(257, [(97, 1), (256, 1)]), [2])
  w.putCode(0, 1)
  w.putCode(1, 1)
  result.add Case(name: "incomplete distance", raw: false, stream: w.wrapped("a"))
  w = dynamicBlock(litSet(257, [(97, 1), (256, 1)]), [1, 1, 1])
  w.put(0, 16)
  result.add Case(name: "over-subscribed distance", raw: false, stream: w.wrapped(""))
  result.add codeLengths("over-subscribed code lengths", [1, 1, 1, 1])
  result.add codeLengths("incomplete code lengths", [0, 0, 0, 2])
  # The one incomplete set RFC 1951 allows: one distance code of one bit.
  w = dynamicBlock(litSet(259, [(97, 2), (256, 2), (257, 2), (258, 2)]), [1])
  w.putCode(0, 2)
  w.putCode(2, 2)
  w.putCode(0, 1)
  w.putCode(1, 2)
  result.add Case(name: "one distance bit", raw: false, stream: w.wrapped("aaaa"))

proc appended(stream: seq[byte]): seq[byte] =
  result = stream
  result.add 0x5A

proc trailingNim(): seq[Case] =
  let data = asBytes("trail")
  result = @[]
  result.add Case(
    name: "deflate trailing", raw: false, stream: appended(deflate(data, 6))
  )
  var bytes = @[42'u8]
  bytes.addDeflate(data, 6)
  result.add Case(
    name: "addDeflate bytes trailing", raw: false, stream: appended(bytes[1 .. ^1])
  )
  var text = "*"
  text.addDeflate(data, 6)
  result.add Case(
    name: "addDeflate string trailing",
    raw: false,
    stream: appended(@(text.toOpenArrayByte(1, text.high))),
  )
  result.add Case(
    name: "deflateRaw trailing", raw: true, stream: appended(deflateRaw(data, 6))
  )
  var rawBytes = @[42'u8]
  rawBytes.addDeflateRaw(data, 6)
  result.add Case(
    name: "addDeflateRaw bytes trailing", raw: true, stream: appended(rawBytes[1 .. ^1])
  )
  var rawText = "*"
  rawText.addDeflateRaw(data, 6)
  result.add Case(
    name: "addDeflateRaw string trailing",
    raw: true,
    stream: appended(@(rawText.toOpenArrayByte(1, rawText.high))),
  )

proc badAdler(): Case =
  var stream = deflate(asBytes("abc"), 6)
  stream[^1] = stream[^1] xor 0xFF
  result = Case(name: "bad adler", raw: false, stream: stream)

proc agree(stream, data: openArray[byte], used: int, raw: bool, name: string) =
  let limit = max(data.len, 1024 * 1024)
  let grown =
    if raw:
      inflateRaw(stream, limit)
    else:
      inflate(stream, limit)
  doAssert grown.ok == (used != 0), name & " " & $grown.status & " zlib used " & $used
  var dst = newSeq[byte](grown.data.len)
  let fixed =
    if raw:
      inflateRawInto(stream, dst)
    else:
      inflateInto(stream, dst)
  doAssert fixed.ok == (used != 0),
    name & " fixed " & $fixed.status & " zlib used " & $used
  if grown.ok:
    doAssert grown.used == used and grown.data == data, name
    doAssert fixed.used == used and fixed.written == data.len and dst == data, name

proc writeCases(f: File, cases: seq[Case]) =
  for c in cases:
    f.write '\x02'
    f.write(if c.raw: '\x00' else: '\x01')
    f.writeBlob(c.stream)

proc checkCases(f: File, cases: seq[Case]) =
  for c in cases:
    let used = f.readCount()
    let data = f.readBlob()
    agree(c.stream, data, used, c.raw, c.name)

proc checkZlibTrailing(f: File) =
  for raw in [false, true]:
    let stream = f.readBlob()
    let used = f.readCount()
    let data = f.readBlob()
    let name = if raw: "zlib raw trailing" else: "zlib trailing"
    agree(stream, data, used, raw, name)

proc pythonCode(
    python: string, args: openArray[string]
): tuple[code: int, output: string] =
  let p = startProcess(python, args = args, options = {poStdErrToStdOut})
  let output = readAll(p.outputStream)
  result = (p.waitForExit(), output)
  p.close()

proc ciSet(): bool =
  let ci = getEnv("CI")
  result = ci.len > 0 and cmpIgnoreCase(ci, "false") != 0

proc run(python: string) =
  let dir = createTempDir("tzlib-", "")
  defer:
    removeDir(dir)
  let requests = dir / "requests"
  let answers = dir / "answers"
  let inputs = samples()
  let cases = badCodeSets() & trailingNim() & @[badAdler()]
  var flags: seq[byte] = @[]
  block:
    let f = open(requests, fmWrite)
    defer:
      f.close()
    for input in inputs:
      f.writeStreams(input, flags)
    f.writeCases(cases)
    f.write '\x03'
    f.writeBlob(asBytes("trail"))

  let script = currentSourcePath.parentDir / "utils" / "zlibcheck.py"
  let ran = pythonCode(python, ["-I", script, requests, answers])
  doAssert ran.code == 0, "zlib helper failed:\n" & ran.output
  let f = open(answers, fmRead)
  defer:
    f.close()
  var flagAt = 0
  for input in inputs:
    f.checkReaders(input)
    f.checkWriters(input, flags, flagAt)
  doAssert flagAt == flags.len
  f.checkCases(cases)
  f.checkZlibTrailing()
  doAssert f.endOfFile

block zlib:
  const Python = when defined(windows): "python" else: "python3"
  let exe = findExe(Python)
  var ready = false
  if exe.len > 0:
    ready = pythonCode(exe, ["-I", "-c", "import zlib"]).code == 0
  if ready:
    run(exe)
  else:
    doAssert not ciSet(), Python & " required in CI"
    echo "Skipping tzlib because ", Python, " is missing"
