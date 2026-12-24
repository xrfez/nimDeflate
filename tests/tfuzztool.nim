## The parts of tools/fuzz.nim that need no clang: the run time it accepts and which files
## count as a finding.
##
## Seen to fail: without `result < 1` in `seconds`, "0 s was accepted"; without the
## slow-unit test in `findings`, "a slow input counted as a finding".

import std/[assertions, os, tempfiles]

import ../tools/fuzz

block run_time:
  doAssert seconds([]) == 60
  doAssert seconds(["20"]) == 20
  for args in [@["0"], @["-5"], @["x"], @["1", "2"]]:
    var accepted = true
    try:
      discard seconds(args)
    except ValueError:
      accepted = false
    doAssert not accepted, args[0] & " s was accepted"

block what_counts:
  let folder = createTempDir("nimDeflate-tfuzztool-", "")
  for name in ["finflate-crash-1", "finflate-slow-unit-2", "fdeflate-oom-3"]:
    writeFile(folder / name, "")
  doAssert findings(folder, "finflate") == @[folder / "finflate-crash-1"],
    "a slow input counted as a finding"
  doAssert findings(folder, "fdeflate") == @[folder / "fdeflate-oom-3"]
  removeDir(folder)
