## Checks raw and wrapped streams against Python's zlib in one batch.
## Corrupting the 9-bit window header failed the growing decoder check.
## Zeroing the level-6 flag failed the empty wrapped return check. Ignoring
## zlib EOF accepted a cut stream. Ignoring unused data accepted a trailing byte.
## Reading zero bytes into an empty sequence raised IndexDefect. Without the
## Python lookup check the local skip failed, and without the CI check it
## skipped on CI too.

import std/[assertions, os, random, tempfiles]
from std/strutils import repeat
import nimDeflate

type Sample = tuple[name: string, data: seq[byte]]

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

proc writeStreams(f: File, input: Sample) =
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
        f.writeBlob(deflate(input.data, level))
        bytes.addDeflate(input.data, level)
        text.addDeflate(input.data, level)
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
      var dst = newSeq[byte](data.len)
      let fixed =
        if raw:
          inflateRawInto(stream, dst)
        else:
          inflateInto(stream, dst)
      doAssert fixed.ok == (used != 0),
        context & " fixed " & $fixed.status & " input " & $stream
      if decoded.ok:
        doAssert decoded.used == used and decoded.data == data,
          context & " input " & $stream
        doAssert fixed.used == used and fixed.written == data.len and dst == data,
          context

proc checkWriters(f: File, input: Sample) =
  for level in 0 .. 9:
    for raw in [false, true]:
      let label = input.name & " level " & $level & " raw=" & $raw
      for path in ["return", "append bytes", "append string"]:
        let used = f.readCount()
        let data = f.readBlob()
        doAssert used > 0 and data == input.data, label & " " & path
      if input.mutate:
        f.checkDamage(raw, label)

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
  doAssert execShellCmd(quoteShellCommand([python, "-I", script, requests, answers])) ==
    0
  let f = open(answers, fmRead)
  defer:
    f.close()
  for input in inputs:
    f.checkReaders(input)
    f.checkWriters(input)
  doAssert f.endOfFile

block zlib:
  const Python = when defined(windows): "python" else: "python3"
  let exe = findExe(Python)
  if exe.len == 0:
    doAssert not existsEnv("CI"), Python & " required in CI"
    echo "Skipping tzlib because ", Python, " is missing"
  else:
    run(exe)
