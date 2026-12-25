## `nim fuzz [SECONDS]`: build the libFuzzer targets in tests/fuzz with the address and
## undefined behaviour sanitizers (clang), seed them, and run them side by side for
## SECONDS each (60 by default). An input that takes 10 seconds is a finding, as a crash is
## (`-timeout=10`; libFuzzer looks every 6 seconds, so an endless loop ends within 16).
## Everything a run writes, apart from Nim's compile cache, goes into a new folder under the
## temporary directory. It is removed when no target finds anything; a finding, a failed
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
  FieldsMember = ## a gzip member with every header field
    "\x1F\x8B\x08\x1E\x00\x00\x00\x00\x00\xFF\x02\x00\x07\x07\x61\x00\x62\x00" &
    "\x67\x8E\x4B\x04\x00\x43\xBE\xB7\xE8\x01\x00\x00\x00"
  FarMatches = ## zeros up to 32,768 bytes, then matches of distance 32,768
    "\x63\x64\x62\x66\x61\x65\x63\xE7\xE0\xE4\xE2\xE6\xE1\xE5\xE3\x17\x10\x14" &
    "\x12\x16\x11\x15\x13\x97\x90\x94\x92\x96\x91\x95\x93\x57\x50\x54\x52\x56" &
    "\x51\x55\x53\xD7\x60" &
    repeat("\x18\x05\xA3\x60\x14\x8C\x82\x51\x30\x0A\x46\xC1\x28", 15) &
    "\x18\x05\xA3\x60\x14\x8C\x82\x51\x30\x0A" & repeat("\x10\x00\x01", 10) &
    "\x10\x00\x0E\x10\xF7\xFF\x23\xEE\xFF\x47\xDC\xFF\x8F\xB8\xFF\x1F\x00"
  FarBack = ## zeros with 40 literals in them, then a match of distance 20,000
    "\x63" & repeat("\x18\x05\xA3\x60\x14\x8C\x82\x51\x30\x0A\x46\xC1\x28", 6) &
    "\x18\x05\xA3\x80\x0E\x80\x91\x89\x99\x85\x95\x8D\x9D\x83\x93\x8B\x9B\x87\x97" &
    "\x8F\x5F\x40\x50\x48\x58\x44\x54\x4C\x5C\x42\x52\x4A\x5A\x46\x56\x4E\x5E\x41" &
    "\x51\x49\x59\x45\x55\x4D\x5D\x83\x61\x14\x8C\x82\x51\x30\x0A\x46\xC1\x28" &
    repeat("\x18\x05\xA3\x60\x14\x8C\x82\x51\x30\x0A\x46\xC1\x28", 8) &
    "\x18\x05\xA3\x60\x14\x8C\x82\x51\x30\x0A\x46\x01\x4D\x01\xB1\xE7\xC3\x01\x00"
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
      name: "fdeflater",
      buildFlags: "--passC:-fno-sanitize-coverage=trace-cmp", # as for fdeflate
      memoryLimit: "-rss_limit_mb=1024",
      inputFlags: "-max_len=512 -len_control=0",
      # The first 10 bytes of each are its format, level and cuts, then come 8 for the
      # flushes when it has any, then its parts.
      seeds: @{
        "text":
          "\x00\x06\x05\x01\x00\x03\x01\x00\x04\x02" & "\x54the cat sat on the mat",
        # 131,073 zeros three times over, cut at the limit
        "slide": "\x01\x01\xFF\xC8\x01\x01\xFF\x01\x00\xC0" & repeat("\xFD\x00", 3),
        # noise of 32,769 bytes, then a copy from 32,768 back, twice
        "far": "\x06\x04\xC5\x01\xFF\x07\xFF\x64\xC8\x00" & repeat("\xDE\xED\x8E", 2),
        "stored": "\x0A\x06\xDF\x01\xFF\x00\xC0\x01\xFF\xFF" & "\xFE\xFE",
        "level 0": "\x0D\x00\xFF\x01\x01\xC0\xFF\xFF\x01\x05" & "\xFE\x04AB\xFE",
        # few values and a long copy, over and over, a byte at a time: one step of the
        # match search reads more than 258 bytes from its start
        "steps":
          "\x07\x08\x01\x01\x01\x01\x00\x00\xAB\x9B" &
          "\x8F\x09\x9D\x8B\xAB\x09\x95\x8B\x93\x08\x9D\xA6\x8F\x06\xA1\x91\x9B\x07" &
          "\x9D\xA7\x9B\x03\x9D\x82",
        "many matches": "\x09\x05\xFF\xD0\x07\xC1\xC0\xFF\x10\x00" & "\xFF\x07\xFF\x03",
        # a full block at level 0, waiting for the byte that says it is not the last
        "waits": "\x04\x00\x01\x01\x01\x01\x40\x40\x40\x40" & "\xEA",
        # one before any input, two in a row, one before `final`
        "flushes":
          "\x34\x06\x05\x01\x00\x03\x01\x00\x04\x02" & "\x00\x05\x00\x03\x01\x00\x02\x07" &
          "\x54the cat sat on the mat",
        # one every few bytes, ended by `feed`, and `flush` for the rest of the stream
        "flushes by feed":
          "\xD1\x04\xFF\x03\xC0\x01\x05\x01\x00\xC0" & "\x02\x01\x03\x02\x01\x00\x03\x02" &
          "\xB7\x05\x9D\x8B",
        # zeros with one at 200,704 bytes, in a block whose start was dropped
        "flush far on":
          "\x10\x01\xFF\xFF\xFF\xFF\x09\x09\x09\x09" & "\xF0\xFF\xFF\xFF\x00\x01\x02\x03" &
          "\xFD\x00\xFD\x00",
        # noise with one where the buffer is full, at level 0
        "flush at the slide":
          "\x12\x00\xFF\xC8\x01\xFF\xFF\x01\xC0\xFF" & "\xDF\x01\xDF\x00\xFF\x02\xC0\x05" &
          "\xFE\xFE\xFE",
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
    Target(
      name: "fpieces",
      inputFlags: "-max_len=4096",
      # The first 11 bytes of each are its limit and cuts. "stored" goes over its limit,
      # "checksum" has a wrong one and "cut" lacks the end of its trailer.
      seeds: @{
        "raw": "\x00\x02\x00\x01\x00\x01\x02\x00\x01\x00\x01" & "\x4B\x04\x00",
        "dynamic":
          "\x04\x21\x00\x01\x00\x02\x07\x01\x00\x03\x05" &
          "\x0D\xC8\x31\x01\x00\x00\x0C\x83\x30\xAD\x40\xFD\x6B\xD8\x9E\x1C\x31\x48" &
          "\x45\xD8\xF6\x7E\x50\x98\xFB\x3E",
        "stored":
          "\x00\x03\x00\x01\x00\x02\x07\x01\x00\x03\x05" &
          "\x01\x04\x00\xFB\xFF\x61\x62\x63\x64",
        "far":
          "\x00\xFF\xFF\x07\x00\x01\xC0\xFF\x01\xC0\x00" &
          "\xED\xC2\x01\x11\x00\x00\x04\x04\x30\x55\xF9\xFE\x1D\xE8\x61\xBB\xF5\xA4" &
          "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00" &
          "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\xE0\xBB\x9E\xDC\x05",
        "full ring": "\x00\xFF\xFF\x01\x01\x01\x01\xFF\xFF\xFF\xFF" & FarMatches,
        "full ring cut": "\x00\xFF\xFF\xFF\xFF\xFF\xFF\xDF\x05\x05\x05" & FarMatches,
        "ring position": "\x00\xFF\xFF\xFF\xFF\xFF\xFF\x64\xDF\xFF\xFF" & FarBack,
        "zlib":
          "\x01\x02\x00\x01\x00\x02\x07\x01\x00\x03\x05" &
          "\x78\x9C\x4B\x04\x00\x00\x62\x00\x62",
        "gzip":
          "\x02\x02\x00\x01\x00\x02\x07\x01\x00\x03\x05" &
          "\x1F\x8B\x08\x00\x00\x00\x00\x00\x00\xFF\x4B\x04\x00\x43\xBE\xB7\xE8\x01" &
          "\x00\x00\x00",
        "fields":
          "\x06\xFF\xFF\x01\x00\x02\x07\x01\x00\x03\x05" & FieldsMember & "\x00\x00",
        "twice":
          "\x06\xFF\xFF\x01\x00\x02\x07\x01\x00\x03\x05" & FieldsMember & FieldsMember,
        "twice by bytes":
          "\x02\xFF\xFF\x01\x01\x01\x01\x01\x01\x01\x01" & FieldsMember & FieldsMember,
        "checksum":
          "\x01\x02\x00\x01\x00\x02\x07\x01\x00\x03\x05" &
          "\x78\x9C\x4B\x04\x00\x00\x62\x00\x63",
        "cut":
          "\x06\x02\x00\x01\x00\x02\x07\x01\x00\x03\x05" &
          "\x1F\x8B\x08\x00\x00\x00\x00\x00\x00\xFF\x4B\x04\x00\x43\xBE\xB7",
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
