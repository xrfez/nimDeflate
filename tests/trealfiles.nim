## tools/realfiles.nim, run on folders made here, never on the system's files: what it
## confirms, and each reason to end with exit code 1.
##
## It is built twice: with the library, and with `Faulty` in the library's place, which
## spoils one call at a time. Only so can a reading that differs be seen.
##
## Seen to fail, each with one check taken out of the program:
## - a PNG file's signature, its missing IDAT, the kind of a chunk, the end of a cut file:
##   `bad_files` or `good_files`;
## - the status, the bytes used, the count of bytes written or the content of a reading, the
##   raw stream inside a zlib one, a `feed` that stands still (the program never ended), one
##   that reports more than its buffer holds, a defect caught: `readings_that_differ`;
## - the reading of what was written, the level in turn: `each_level_is_written`;
## - the level in turn after a file that was refused: `refused_files_turn_the_level`;
## - the size of a file, the size of its content, the exact limit, the bytes a reading that is
##   too long must have: `too_large_for_the_limit`;
## - the free memory, the part of it that one file may need: `too_large_for_the_memory`;
## - a folder that cannot be opened, a link given or found, a pipe: `folders_not_read`;
## - exit code 1 after a failure, or with no byte confirmed: `bad_files`, `nothing_confirmed`.
##
## Under `nim asan`, without `detect_leaks=0` for the planted defect, `readings_that_differ`
## failed on the leaks. A leak planted in the program failed `good_files`.

import std/[assertions, os, osproc, sequtils, strtabs, strutils, tempfiles]
import nimDeflate
import nimDeflate/crc32
when not defined(windows):
  import std/posix

const
  Root = currentSourcePath().parentDir.parentDir
  Faulty = """
import std/os
import "$ROOT/src/nimDeflate" as real
export real except
  gunzip, inflate, inflateRaw, gunzipInto, inflateInto, inflateRawInto, feed, gzip,
  deflate, deflateRaw

let fault = getEnv("REALFILES_FAULT") ## "CALL KIND", or "WRITER LEVEL"

proc spoil(call: string, status: var InflateStatus, used: var int, data: var openArray[byte]) =
  if fault == call & " status": status = isTrailing
  elif fault == call & " used": dec used
  elif fault == call & " bytes": data[0] = data[0] xor 1
  elif fault == call & " long": status = isTooLong
  elif fault == call & " defect": raise newException(IndexDefect, "a planted defect")

template reader(name: untyped) =
  proc name*[T: char | byte](src: openArray[T], limit: int): Inflated =
    result = real.name(src, limit)
    spoil(astToStr(name), result.status, result.used, result.data)

template intoReader(name: untyped) =
  proc name*[T: char | byte](src: openArray[T], dst: var openArray[byte]): InflateResult =
    result = real.name(src, dst)
    spoil(astToStr(name), result.status, result.used, dst)
    if fault == astToStr(name) & " written": inc result.written

template writer(name: untyped) =
  proc name*(src: openArray[byte], level: range[0 .. 9]): seq[byte] =
    if fault == astToStr(name) & " " & $level:
      result = real.name(src.toOpenArray(1, src.high), level)
    else:
      result = real.name(src, level)

reader gunzip
reader inflate
reader inflateRaw
intoReader gunzipInto
intoReader inflateInto
intoReader inflateRawInto
writer gzip
writer deflate
writer deflateRaw

proc feed*[T: char | byte](
    s: var Inflater, src: openArray[T], dst: var openArray[byte], final = false
): FeedResult =
  result = real.feed(s, src, dst, final)
  if fault == "feed bytes" and result.written > 0:
    dst[0] = dst[0] xor 1
  elif fault == "feed used":
    dec result.used
  elif fault == "feed written" and result.written == dst.len and result.total == dst.len:
    inc result.written # once: at the first buffer that is full
  elif fault == "feed stuck":
    result = FeedResult(state: fsNeedInput)
  elif fault == "feed status" and result.state == fsDone:
    var other = initInflater(dfZlib, 0)
    var none: array[1, byte]
    result = real.feed(other, "no header", none, true)
"""

const MaxSize = 100_000 ## the limit of the program built with `Faulty`

let
  scratch = createTempDir("nimDeflate-trealfiles-", "")
  memInfo = scratch / "meminfo" ## what that program reads the free memory from
  content = "The same words, and the same words again. ".repeat(100)

proc build(name, flags: string): Process =
  ## Starts building the program as the tester builds the tests (its --flags).
  let command =
    quoteShell(getCurrentCompilerExe()) & " c --hints:off --warnings:off " &
    getEnv("NIM_TEST_FLAGS") & " " & flags & " --nimcache:" &
    quoteShell(scratch / "cache-" & name) & " -o:" &
    quoteShell(scratch / name.addFileExt(ExeExt)) & " " &
    quoteShell(Root / "tools" / "realfiles.nim")
  result = startProcess(command, options = {poEvalCommand, poParentStreams})

proc run(
    program: string, folders: openArray[string], fault = ""
): tuple[output: string, exitCode: int] =
  var command = quoteShell(scratch / program.addFileExt(ExeExt))
  for folder in folders:
    command.add " " & quoteShell(folder)
  let env = newStringTable(modeCaseSensitive)
  for key, value in envPairs():
    env[key] = value
  env["REALFILES_FAULT"] = fault
  if fault.endsWith(" defect"):
    # Nim runs no destructors on a defect's way through a proc that is `raises: []`, so the
    # bytes read by then are leaked. The last of two settings counts.
    env["ASAN_OPTIONS"] = getEnv("ASAN_OPTIONS") & ":detect_leaks=0"
  result = execCmdEx(command, env = env)
  # LeakSanitizer can exit with the same code as a run that is to fail.
  doAssert "LeakSanitizer: detected memory leaks" notin result.output, result.output

proc folder(name: string, files: varargs[(string, string)]): string =
  result = scratch / name
  createDir(result)
  for (file, bytes) in files:
    writeFile(result / file, bytes)

proc text(bytes: seq[byte]): string =
  result = newString(bytes.len)
  for i, value in bytes:
    result[i] = value.char

proc chunk(kind, data: string): string =
  proc bigEndian(value: uint32): string =
    result = ""
    for shift in [24, 16, 8, 0]:
      result.add char(value shr shift and 0xFF)

  let body = kind & data
  bigEndian(data.len.uint32) & body &
    bigEndian(crc32(body.toOpenArrayByte(0, body.high)))

proc png(parts: varargs[string]): string =
  ## A PNG file of one row of gray pixels, its image data in the IDAT chunks `parts`.
  result = "\x89PNG\r\n\x1a\n"
  result.add chunk("IHDR", "\0\0\x10\x67\0\0\0\1\x08\0\0\0\0")
  for part in parts:
    result.add chunk("IDAT", part)
  result.add chunk("IEND", "")

proc fails(folders: openArray[string], reasons: varargs[string]) =
  let (output, code) = run("realfiles", folders)
  for reason in reasons:
    doAssert reason in output, "missing \"" & reason & "\" in:\n" & output
  doAssert code == 1, "exit code " & $code & " after:\n" & output

let
  goodGz = gzip(content).text
  image = deflate(content).text
  goodPng = png(image[0 ..< 20], image[20 .. ^1])

block builds:
  writeFile(
    folder("faulty-library") / "nimDeflate.nim",
    Faulty.replace("$ROOT", Root.replace('\\', '/')),
  )
  let processes = [
    build("realfiles", ""),
    # Without --skipParentCfg the `src` of nim.cfg would come before this path.
    build(
      "faulty",
      "--skipParentCfg -d:realfilesMaxSize=" & $MaxSize & " " &
        quoteShell("-d:realfilesMemInfo=" & memInfo) & " --path:" &
        quoteShell(scratch / "faulty-library"),
    ),
  ]
  for process in processes:
    let code = process.waitForExit
    process.close
    doAssert code == 0, "tools/realfiles.nim does not build"

block good_files:
  let good = folder("good", ("a.gz", goodGz), ("b.PNG", goodPng), ("c.txt", "text"))
  discard folder("good" / "inner", ("a.gz", gzip(content).text & goodGz))
  let (output, code) = run("realfiles", [good])
  let size = content.len
  doAssert output ==
    ".gz files confirmed: 2, " & $(3 * size) & " bytes\n" & "PNG files confirmed: 1, " &
    $size & " bytes\n", output
  doAssert code == 0, "good files were refused"

block bad_files:
  var flipped = goodGz
  flipped[^8] = char(flipped[^8].ord xor 1) # the checksum's first byte
  let bad = folder(
    "bad",
    ("cut.gz", goodGz[0 ..< goodGz.len div 2]),
    ("cut.png", goodPng[0 ..< 60]),
    ("flipped.gz", flipped),
    ("good.gz", goodGz),
    ("no-idat.png", png()),
    ("text.gz", "text"),
    ("text.png", "text"),
  )
  # The good file is confirmed, and each other one is named although others failed before.
  fails(
    [bad],
    bad / "cut.gz: refused: isTruncated (the compressed data ends too soon), ",
    bad / "cut.png: refused: isTruncated (the compressed data ends too soon), ",
    bad /
      "flipped.gz: refused: isBadChecksum (the checksum or decoded size does not match), ",
    bad / "no-idat.png: a PNG file without image data (IDAT)",
    bad /
      "text.gz: refused: isBadHeader (the stream header is not valid, or the input may be in another format than the call reads (raw Deflate, zlib, gzip)), ",
    bad / "text.png: not a PNG file",
    ".gz files confirmed: 1, " & $content.len & " bytes",
    "failed: 6, named above",
  )

block nothing_confirmed:
  const Reason = "no byte was confirmed"
  fails([], Reason)
  fails([folder("empty")], Reason)
  fails(
    [folder("no-content", ("a.gz", gzip("").text))], Reason, "confirmed: 1, 0 bytes"
  )

block folders_not_read:
  # Beside a good folder, so that only the bad one can be the reason.
  let good = scratch / "good"
  fails([scratch / "nowhere", good], scratch / "nowhere: ", "failed: 1", "confirmed: 2")
  when not defined(windows):
    let linked = folder("linked", ("a.gz", goodGz))
    createSymlink(good, linked / "folder")
    createSymlink(good / "a.gz", linked / "b.gz")
    # Opening a pipe that nobody writes to would wait forever.
    doAssert mkfifo(cstring(linked / "pipe.gz"), 0o600) == 0
    let (output, code) = run("realfiles", [linked])
    doAssert code == 0 and ".gz files confirmed: 1," in output, "followed:\n" & output
    fails(
      [linked / "folder", good], "folder: a link, which is not followed", "failed: 1"
    )

    # Too long a path cannot be opened, not even by root, whom no permission stops.
    let deep = folder("deep", ("a.gz", goodGz))
    let name = "d".repeat(200)
    let start = getCurrentDir()
    setCurrentDir(deep)
    for _ in 1 .. 25:
      createDir(name)
      setCurrentDir(name)
    fails([deep], name & ": ", "failed: 1", "confirmed: 1")
    for _ in 1 .. 25:
      setCurrentDir("..")
      removeDir(name)
    setCurrentDir(start)

block readings_that_differ:
  let one = folder("one", ("a.gz", goodGz), ("b.png", goodPng))
  let (output, code) = run("faulty", [one])
  doAssert code == 0, "without a fault:\n" & output

  proc check(fault, reason: string) =
    let (output, code) = run("faulty", [one], fault)
    doAssert reason in output, fault & " gave no \"" & reason & "\":\n" & output
    doAssert code == 1, fault & " passed:\n" & output

  const
    Trailing = "isTrailing ("
    Kinds = {"status": Trailing, "used": "isOk (", "bytes": "other bytes"}
  for (kind, reason) in Kinds:
    for (call, form) in {
      "gunzipInto": "dfGzip Into",
      "inflateInto": "dfZlib Into",
      "inflateRaw": "dfRaw growing",
      "inflateRawInto": "dfRaw Into",
    }:
      check(call & " " & kind, "read, " & form & ": " & reason)
  let tooMany = $(content.len + 1) & " of " & $content.len & " bytes written"
  for (call, form) in {
    "gunzipInto": "dfGzip Into",
    "inflateInto": "dfZlib Into",
    "inflateRawInto": "dfRaw Into",
  }:
    check(call & " written", "read, " & form & ": " & tooMany)
  for call in ["gunzip", "inflate"]:
    check(call & " status", "refused: " & Trailing)
    check(call & " used", "refused: isOk (")
    check(call & " bytes", "other bytes")
  check("feed status", "read, dfGzip feed: isBadHeader (")
  check("feed used", "read, dfGzip feed: isOk (")
  check("feed written", "read, dfGzip feed: " & tooMany)
  check("feed bytes", "read, dfGzip feed: other bytes")
  check("feed stuck", "read, dfGzip feed: isTruncated (")
  check("gunzip defect", "a.gz: a planted defect")

block too_large_for_the_limit:
  let
    zeros = gzip("\0".repeat(MaxSize + 1)).text
    large = folder(
      "large",
      ("content.gz", zeros),
      ("content.png", png(deflate("\0".repeat(MaxSize + 1)).text)),
      ("file.gz", "\0".repeat(MaxSize + 1)),
      ("file.png", "\0".repeat(MaxSize + 1)),
    )
    exact = folder("exact", ("a.gz", gzip("\0".repeat(MaxSize)).text))
  writeFile(memInfo, "MemAvailable: 99999999 kB\n")
  # The good folder comes last: it is read although four files before it were not.
  let (output, code) = run("faulty", [large, exact])
  for reason in [
    "content.gz: not checked: the content is over 100000 bytes",
    "content.png: not checked: the content is over 100000 bytes",
    "file.gz: not checked: the file is over 100000 bytes",
    "file.png: not checked: the file is over 100000 bytes",
  ]:
    doAssert large / reason in output, "no \"" & reason & "\":\n" & output
  doAssert output.endsWith(
    ".gz files confirmed: 1, 100000 bytes\nPNG files confirmed: 0, 0 bytes\n" &
      "not checked, too large: 4, named above\n"
  ), output
  doAssert code == 0, "exit code " & $code & " after:\n" & output

  let (nothing, nothingCode) = run("faulty", [large])
  doAssert "no byte was confirmed" in nothing and nothingCode == 1, nothing

  # A reading that says too long of a content within the limit is refused.
  let (wrong, wrongCode) = run("faulty", [scratch / "one"], "gunzip long")
  doAssert "a.gz: refused: isTooLong (" in wrong and wrongCode == 1, wrong

block too_large_for_the_memory:
  # A twelfth of 120 kB is 10240 bytes.
  writeFile(
    memInfo, "MemTotal: 999999 kB\nMemFree: 1 kB\nMemAvailable: 120 kB\nCached: 1 kB\n"
  )
  let memory = folder(
    "memory",
    ("large.gz", gzip("\0".repeat(10241)).text),
    ("exact.gz", gzip("\0".repeat(10240)).text),
  )
  let (output, code) = run("faulty", [memory])
  doAssert output ==
    memory / "large.gz: not checked: the content is over 10240 bytes\n" &
    ".gz files confirmed: 1, 10240 bytes\nPNG files confirmed: 0, 0 bytes\n" &
    "not checked, too large: 1, named above\n", output
  doAssert code == 0, "exit code " & $code & " after:\n" & output
  removeFile(memInfo)

block each_level_is_written:
  var files: seq[(string, string)] = @[]
  for i in 0 .. 9:
    files.add ($i & ".gz", goodGz)
  let ten = folder("ten", files)
  for (call, format) in {"gzip": "dfGzip", "deflate": "dfZlib", "deflateRaw": "dfRaw"}:
    for level in 0 .. 9:
      let (output, code) = run("faulty", [ten], call & " " & $level)
      let reason = ".gz: written at level " & $level & ", " & format
      doAssert reason in output, "no \"" & reason & "\":\n" & output
      doAssert code == 1, output

block refused_files_turn_the_level:
  # The folders are read in the order given, so the good file comes after `level` refused ones.
  for (file, good, call) in [("a.gz", goodGz, "gzip"), ("b.png", goodPng, "deflate")]:
    let refused = folder("refused " & call, (file, "text"))
    let last = folder("last " & call, (file, good))
    for level in 1 .. 9:
      let fault = call & " " & $level
      let (output, _) = run("faulty", newSeqWith(level, refused) & last, fault)
      let reason = last / file & ": written at level " & $level
      doAssert reason in output, "no \"" & reason & "\":\n" & output

removeDir(scratch)
