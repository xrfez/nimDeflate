## A compression level that is not 0 to 9 stops every call that takes one, and
## `initDeflater`, before anything is written.
##
## The calls are made here at a level that no range check has seen, so in this build,
## whatever it is, the library's own check is what stops them. An `int` a program holds is
## tried in two programs built from utils/levelprobe.nim without range checks, where the
## library's check is all there is. Each sees a break that a debug run of this file
## otherwise passes:
##
## - `-d:danger`: a check left out of danger builds, under `when not defined(danger)`.
## - `--checks:off` alone: a check made only
##   `when defined(danger) or compileOption("rangeChecks")`.
##
## No debug or release program is built: there the caller's range check stops an `int`
## before the library is reached. In a `const` it does so with checks off too, which is
## why a `const` is only asked for the compiler's error.
##
## With -d:danger, leaving out `checkLevel` failed "deflateBytes went on at level 10" for
## `deflate`, and the same for the other five calls and `initDeflater`, each with its name.
## `checkLevel` without `value < 0` let level -1 through, without `value > 9` level 10.
## Asking after the gzip header was written failed "addGzipBytes wrote before it stopped at
## level 10". Under `nim asan`, asking after the result was reserved, or after overlapping
## input was copied, ended the run with leaks.
## With `checkWrongLevels` left out as well, the programs of
## `checkLevelsInBuilds` printed "deflateRawBytes: went on" and "startDeflater: went on".
## Each of the two `when` lines above around the condition in `checkLevel` failed its own
## program with "deflateBytes: went on".

import std/[assertions, os, osproc, sequtils, strutils, tempfiles]
import nimDeflate
import utils/levelprobe

const WrongLevels = [10, -1, high(int), low(int)]

proc checkOverlapping(level: Level) =
  ## Input that is part of the target is copied first. `nim asan` sees a copy that leaks.
  template stops(append: untyped) =
    var target = "kept"
    doAssertRaises RangeDefect:
      target.append(target, level)
    doAssert target == "kept"

  stops addDeflate
  stops addDeflateRaw
  stops addGzip

proc checkWrongLevels() =
  ## A level that no range check has seen, in this build, whatever it is.
  for level in WrongLevels:
    for call in Call:
      var target = "kept"
      var message = ""
      try:
        call.compress(target, cast[Level](level))
      except RangeDefect as e:
        message = e.msg
      doAssert message.len > 0, $call & " went on at level " & $level
      doAssert message == "level is " & $level & ", not 0 to 9", $call & ": " & message
      doAssert target == "kept", $call & " wrote before it stopped at level " & $level
    checkOverlapping(cast[Level](level))

proc compilerFlags(): seq[string] =
  ## The flags of this test run that choose the C compiler. The builds below set their
  ## checks themselves.
  result = @[]
  for flag in parseCmdLine(getEnv("NIM_TEST_FLAGS")):
    if flag.split({':', '='}, maxsplit = 1)[0] in
        ["--cc", "--clang.exe", "--clang.linkerexe", "--gcc.exe", "--gcc.linkerexe"]:
      result.add flag

proc checkLevelsInBuilds() =
  ## An `int` from the command line as the level, in programs without range checks, and a
  ## wrong level in a `const`.
  const
    Builds = [("danger", "-d:danger"), ("unchecked", "--checks:off")]
    InConst = "import levelprobe\nconst packed = compressed($1, $2)\n"
  let utils = currentSourcePath().parentDir / "utils"
  let dir = createTempDir("nimDeflate-levels-", "")
  defer:
    removeDir(dir)

  proc nim(command, name: string, args: varargs[string]): string =
    quoteShellCommand(
      @[getCurrentCompilerExe(), command, "--hints:off", "--warnings:off"] &
        # Several compiles run at once (execProcesses, NIM_TEST_JOBS): at most 2 C
        # compilers for each.
        @["--parallelBuild:2"] & compilerFlags() &
        @["--path:" & utils.parentDir.parentDir / "src"] &
        @["--path:" & utils, "--nimcache:" & dir / name & "-cache"] & @args
    )

  var compiles: seq[string] = @[]
  for (name, flag) in Builds:
    compiles.add nim(
      "c", name, flag, "-o:" & dir / name.addFileExt(ExeExt), utils / "levelprobe.nim"
    )
  let jobs = parseInt(getEnv("NIM_TEST_JOBS", $(countProcessors() div 2)))
  doAssert execProcesses(compiles, n = clamp(jobs, 1, compiles.len)) == 0,
    "tests/utils/levelprobe.nim does not compile"

  for (name, _) in Builds:
    let program = quoteShell(dir / name.addFileExt(ExeExt))
    for level in WrongLevels:
      let message = "level is " & $level & ", not 0 to 9"
      let (output, code) = execCmdEx(program & " " & $level)
      doAssert code == 0, name & ": " & output
      doAssert output.splitLines.filterIt(it.len > 0) ==
        Call.toSeq.mapIt($it & ": " & message), name & ":\n" & output
    # Nothing catches it here: the program must end.
    let (output, code) = execCmdEx(program & " 10 deflateBytes")
    doAssert code != 0 and "[RangeDefect]" in output, name & " went on: " & output

  let source = dir / "inconst.nim"
  for call in [deflateBytes, startDeflater]:
    writeFile(source, InConst % [$call, "10"])
    let (output, code) = execCmdEx(nim("check", "const", "-d:danger", source))
    doAssert code != 0 and "'10' to '[0..9]'" in output,
      $call & " in a const: " & output

proc main*() =
  checkWrongLevels()
  checkLevelsInBuilds()

when isMainModule:
  main()
