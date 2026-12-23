## Checks raw and wrapped streams against Python's zlib in one batch.
## Corrupting the 9-bit window header failed the growing decoder check.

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

proc readBlob(f: File): seq[byte] =
  var size = 0
  for shift in countup(0, 24, 8):
    size = size or (f.readChar.ord shl shift)
  result = newSeq[byte](size)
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
      f.writeBlob(input.data)

  let script = currentSourcePath.parentDir / "utils" / "zlibcheck.py"
  doAssert execShellCmd(quoteShellCommand([python, "-I", script, requests, answers])) ==
    0
  let f = open(answers, fmRead)
  defer:
    f.close()
  for input in inputs:
    f.checkReaders(input)
  doAssert f.endOfFile

block zlib:
  const Python = when defined(windows): "python" else: "python3"
  let exe = findExe(Python)
  if exe.len == 0:
    doAssert not existsEnv("CI"), Python & " required in CI"
    echo "Skipping tzlib because ", Python, " is missing"
  else:
    run(exe)
