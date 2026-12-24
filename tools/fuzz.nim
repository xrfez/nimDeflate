## `nim fuzz [SECONDS]`: build the libFuzzer targets in tests/fuzz with the address and
## undefined behaviour sanitizers (clang), seed them, and run them side by side for
## SECONDS each (60 by default). An input that takes 10 seconds is a finding, as a crash is
## (`-timeout=10`; libFuzzer looks every 6 seconds, so an endless loop ends within 16).
## Everything a run writes, apart from Nim's compile cache, goes into a new folder under the
## temporary directory. It is removed when neither target finds anything; a finding, a failed
## build and an interrupted run leave it.
## `kill -TERM PID` of the outer `nim` leaves the targets running for SECONDS.

import std/[cmdline, os, osproc, strutils, tempfiles]

type Target = object
  name: string
  buildFlags: string ## what this target's build needs beyond the common flags
  memoryLimit: string ## its `-rss_limit_mb`, empty for libFuzzer's own
  inputFlags: string ## how its inputs are made
  seeds: seq[tuple[name, bytes: string]]

const
  Usage = "usage: nim fuzz [SECONDS], a whole number from 1"
  Sanitizers = "-fsanitize=fuzzer,address,undefined"
  InputSeconds = 10 ## the time one input may take
  TimeLimit = "-timeout=" & $InputSeconds ## without it 1,200 s hold
  SlowReport = "-report_slow_units=" & $InputSeconds
  Targets = [
    Target(
      name: "fdeflate",
      # Comparison tracing is off: in the match search it costs most of the speed.
      buildFlags: "--passC:-fno-sanitize-coverage=trace-cmp",
      memoryLimit: "-rss_limit_mb=1024",
      inputFlags: "-max_len=4096 -len_control=0",
      seeds: @{
        "text": "\x06\x00the cat sat on the mat",
        "run": "\x01\x0E\x00",
        "far": "\x09\xD9",
      },
    ),
    Target(
      name: "finflate",
      inputFlags: "-max_len=16384",
      seeds: @{
        "raw": "\x01\x00\x4B\x04\x00",
        "zlib": "\x01\x00\x78\x9C\x4B\x04\x00\x00\x62\x00\x62",
        "gzip":
          "\x01\x00\x1F\x8B\x08\x00\x00\x00\x00\x00\x00\xFF\x4B\x04\x00" &
          "\x43\xBE\xB7\xE8\x01\x00\x00\x00",
      },
    ),
  ]

proc seconds*(args: openArray[string]): int =
  ## The run time `args` ask for. Raises `ValueError` for anything but nothing or one
  ## whole number from 1 (libFuzzer takes 0 as no limit).
  if args.len > 1:
    raise newException(ValueError, Usage)
  elif args.len == 0:
    result = 60
  else:
    result = parseInt(args[0])
    if result < 1:
      raise newException(ValueError, Usage)

proc limits(target: string): string =
  ## The libFuzzer limits of `target` that a run and the replay of its finding share.
  result = TimeLimit
  for known in Targets:
    if known.name == target and known.memoryLimit.len > 0:
      result.add " " & known.memoryLimit

proc runFlags*(target: string): string =
  ## The libFuzzer limits and input settings of a run of `target`.
  result = limits(target) & " " & SlowReport
  for known in Targets:
    if known.name == target:
      result.add " " & known.inputFlags

proc replay*(scratch, target, input: string): string =
  ## The command that runs `target` on `input` again.
  quoteShell(scratch / target) & " " & limits(target) & " " & quoteShell(input)

proc findings*(folder, target: string): seq[string] =
  ## The inputs `target` saved in `folder`.
  result = @[]
  for path in walkFiles(folder / target & "-*"):
    result.add path

proc build(root, scratch: string, target: Target) =
  let command =
    quoteShell(getCurrentCompilerExe()) &
    " c --hints:off --path:src --cc:clang --panics:on --noMain:on -d:noSignalHandler" &
    " -d:useMalloc -g -d:release --passC:\"" & Sanitizers &
    " -fno-sanitize-recover=undefined\" " & target.buildFlags & " --passL:\"" &
    Sanitizers & "\" -o:" & quoteShell(scratch / target.name) & " " &
    quoteShell("tests" / "fuzz" / target.name & ".nim")
  if execCmd("cd " & quoteShell(root) & " && " & command) != 0:
    quit "nim fuzz: " & target.name & " did not build"

proc start(scratch: string, target: Target, time: int): Process =
  ## The target's run, its output in `scratch`/NAME.log and its findings in
  ## `scratch`/found, their names starting with the target's.
  let corpus = scratch / "corpus-" & target.name
  createDir(corpus)
  for seed in target.seeds:
    writeFile(corpus / seed.name, seed.bytes)
  let command =
    quoteShell(scratch / target.name) & " " & runFlags(target.name) & " -max_total_time=" &
    $time & " " & quoteShell(
      "-artifact_prefix=" & scratch / "found" / target.name & "-"
    ) & " " & quoteShell(corpus) & " > " & quoteShell(scratch / target.name & ".log") &
    " 2>&1"
  result = startProcess(command, options = {poEvalCommand, poParentStreams})

proc report*(scratch, target: string, code: int): bool =
  ## Prints how the run of `target` that ended with `code` went. True when it found nothing.
  let log = readFile(scratch / target & ".log").strip.splitLines
  let inputs = findings(scratch / "found", target)
  # An input that ends between two looks of libFuzzer's timer is saved as a slow unit, and
  # the run still ends with 0.
  result = code == 0 and inputs.len == 0
  if result:
    echo target, ": ", log[^1]
  else:
    echo log[max(0, log.len - 60) .. ^1].join("\n")
    echo target,
      " failed (exit code ", code, "); the whole output: ", scratch / target & ".log"
    for input in inputs:
      echo "found input: ", input
      echo "replay it:   ", replay(scratch, target, input)

proc main() =
  var time = 0
  try:
    time = seconds(commandLineParams())
  except ValueError:
    quit Usage
  let root = currentSourcePath().parentDir.parentDir
  let scratch = createTempDir("nimDeflate-fuzz-", "")
  createDir(scratch / "found")
  for target in Targets:
    build(root, scratch, target)
  echo "fuzzing for ", time, " s in ", scratch
  var runs: seq[Process] = @[]
  for target in Targets:
    runs.add start(scratch, target, time)
  var failed = false
  for i, run in runs:
    let code = run.waitForExit
    run.close
    if not report(scratch, Targets[i].name, code):
      failed = true
  if failed:
    quit QuitFailure
  removeDir(scratch)

when isMainModule:
  main()
