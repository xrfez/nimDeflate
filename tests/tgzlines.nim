## Run the gzip guide with two files and check the iterator from the same block.
## The old example created a file. Removing line.add or CR removal changed the lines.
## Skipping the final error accepted cuts. Dropping the length check or raising
## the default accepted long lines. Counting CR rejected a line at the limit.
## Without close, break left a descriptor open on Linux.

import std/[assertions, os, osproc, strutils, tempfiles]
from nimDeflate import gzip

const Checks = """
import std/[assertions, sequtils]

doAssert toSeq(walkDir(".")).len == 0, "the program created a file"

const path = "lines.gz"

proc checkLines(text, ending: string, level: range[0..9]) =
  writeFile(path, gzip(text, level))
  var expected = text.split(ending)
  if expected[^1] == "":
    expected.setLen(expected.len - 1)
  doAssert toSeq(gzLines(path)) == expected, "lines differ at input length " & $text.len

for level in [0, 6]:
  for ending in ["\n", "\r\n"]:
    for size in [0, 1, 65535, 65536, 65537, 200000]:
      let line = repeat('x', size)
      checkLines(line, ending, level)
      checkLines(line & ending, ending, level)

proc checkError(expected: seq[string], reason: string, maxLine = 1 shl 20, limit = int64.high) =
  var lines: seq[string] = @[]
  try:
    for line in gzLines(path, maxLine, limit):
      lines.add(line)
    doAssert false, "expected IOError for " & path
  except IOError as e:
    doAssert path in e.msg and reason in e.msg, e.msg
    if reason == "maxLine":
      doAssert $maxLine in e.msg, e.msg
    doAssert lines == expected, "wrong lines before " & e.msg

block cuts:
  let text = "one\ntwo\nlast"
  writeFile(path, gzip(text, level = 0))
  let packed = readFile(path)
  for cut in 0..<packed.len:
    let prefix = packed[0..<cut]
    writeFile(path, prefix)
    let decoded = gunzip(prefix, text.len).toString
    checkError(decoded.split('\n')[0..^2], "")

block members:
  writeFile(path, gzip("one\ntw") & gzip("") & gzip("o\n\nlast"))
  doAssert toSeq(gzLines(path, limit = 13)) == "one\ntwo\n\nlast".split('\n')
  checkError(@["one", "two", ""], "isTooLong", limit = 12)

block bounds:
  for ending in ["\n", "\r\n", ""]:
    for size in [0, 3, 65535, 65536]:
      let line = repeat('x', size)
      writeFile(path, gzip(line & ending))
      let expected = if size == 0 and ending == "": newSeq[string]() else: @[line]
      doAssert toSeq(gzLines(path, maxLine = size)) == expected
      writeFile(path, gzip(line & "x" & ending))
      checkError(@[], "maxLine", maxLine = size)
  writeFile(path, gzip("abc\r"))
  doAssert toSeq(gzLines(path, maxLine = 4)) == @["abc\r"]
  checkError(@[], "maxLine", maxLine = 3)

  let longest = repeat('x', 1 shl 20)
  writeFile(path, gzip(longest & "\r\n"))
  doAssert toSeq(gzLines(path)) == @[longest]
  writeFile(path, gzip(longest & "x"))
  doAssertRaises IOError:
    discard toSeq(gzLines(path))

when defined(linux):
  proc descriptors(): int =
    toSeq(walkDir("/proc/self/fd")).len

  writeFile(path, gzip("one\ntwo\n"))
  let before = descriptors()
  for line in gzLines(path):
    break
  doAssert descriptors() == before, "break left the file open"
"""

proc main() =
  let root = currentSourcePath().parentDir.parentDir
  let page = readFile(root / "docs/guide/gz-lines.md").split("```")
  doAssert page.len == 3
  doAssert page[1].startsWith("nim") and "iterator gzLines" in page[1]
  let dir = createTempDir("nimDeflate-gzlines-", "")
  defer:
    removeDir(dir)
  let runDir = dir / "run"
  createDir(runDir)
  let file = dir / "example.nim"
  writeFile(file, page[1].substr("nim".len) & Checks)
  let first = dir / "first.gz"
  let second = dir / "second.gz"
  writeFile(first, gzip("first\n"))
  writeFile(second, gzip("second"))
  let original = [readFile(first), readFile(second)]
  let (output, code) = execCmdEx(
    quoteShellCommand(
      @[getCurrentCompilerExe(), "r", "--hints:off", "--warnings:off"] &
        parseCmdLine(getEnv("NIM_TEST_FLAGS")) &
        @["--path:" & root / "src", "--nimcache:" & dir / "cache", file, first, second]
    ),
    workingDir = runDir,
  )
  doAssert code == 0, output
  doAssert output.splitLines() == @["first", "second", ""], output
  doAssert [readFile(first), readFile(second)] == original, "input files changed"

main()
