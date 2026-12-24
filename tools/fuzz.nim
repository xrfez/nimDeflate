## `nim fuzz [SECONDS]`: build the libFuzzer targets in tests/fuzz with the address and
## undefined behaviour sanitizers (clang), seed them, and run them side by side for
## SECONDS each (60 by default). Everything goes into a new folder under the temporary
## directory, which is removed when neither target finds anything and kept otherwise.

import std/[cmdline, os, osproc, strutils, tempfiles]

type Target = object
  name: string
  buildFlags: string ## what this target's build needs beyond the common flags
  runFlags: string ## its libFuzzer limits
  seeds: seq[tuple[name, bytes: string]]

const
  Usage = "usage: nim fuzz [SECONDS], a whole number from 1"
  Sanitizers = "-fsanitize=fuzzer,address,undefined"
  Targets = [
    Target(
      name: "fdeflate",
      # Comparison tracing is off: in the match search it costs most of the speed.
      buildFlags: "--passC:-fno-sanitize-coverage=trace-cmp",
      runFlags: "-max_len=4096 -len_control=0 -rss_limit_mb=1024",
      seeds: @{
        "text": "\x06\x00the cat sat on the mat",
        "run": "\x01\x0E\x00",
        "far": "\x09\xD9",
      },
    ),
    Target(
      name: "finflate",
      runFlags: "-max_len=16384",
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
  if args.len == 0:
    result = 60
  elif args.len == 1:
    result = parseInt(args[0])
  if result < 1:
    raise newException(ValueError, Usage)

proc findings*(folder, target: string): seq[string] =
  ## The inputs in `folder` on which `target` failed. A slow input does not fail a run.
  result = @[]
  for path in walkFiles(folder / target & "-*"):
    if not path.extractFilename.startsWith(target & "-slow-unit-"):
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
    quoteShell(scratch / target.name) & " " & target.runFlags & " -max_total_time=" &
    $time & " " & quoteShell(
      "-artifact_prefix=" & scratch / "found" / target.name & "-"
    ) & " " & quoteShell(corpus) & " > " & quoteShell(scratch / target.name & ".log") &
    " 2>&1"
  result = startProcess(command, options = {poEvalCommand, poParentStreams})

proc report(scratch, target: string, code: int) =
  let log = readFile(scratch / target & ".log").strip.splitLines
  if code == 0:
    echo target, ": ", log[^1]
  else:
    echo log[max(0, log.len - 60) .. ^1].join("\n")
    echo target,
      " failed with exit code ", code, "; the whole output: ", scratch / target & ".log"
    for input in findings(scratch / "found", target):
      echo "found input: ", input
      echo "replay it:   ", quoteShell(scratch / target), " ", quoteShell(input)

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
    report(scratch, Targets[i].name, code)
    failed = failed or code != 0
  if failed:
    quit QuitFailure
  removeDir(scratch)

when isMainModule:
  main()
