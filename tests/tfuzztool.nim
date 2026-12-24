## The parts of tools/fuzz.nim that need no clang: the run time it accepts and which runs
## count as failed.
##
## Seen to fail: without `result < 1` in `seconds`, "0 s was accepted"; without
## `inputs.len == 0` in `report`, "a saved slow input passed"; without `code == 0` there,
## "exit code 1 passed".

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

block what_fails:
  let folder = createTempDir("nimDeflate-tfuzztool-", "")
  createDir(folder / "found")
  for target in ["fdeflate", "finflate"]:
    writeFile(folder / target & ".log", "Done 4 runs in 12 second(s)\n")
  let slow = folder / "found" / "finflate-slow-unit-1"
  writeFile(slow, "")
  doAssert findings(folder / "found", "finflate") == @[slow]
  doAssert not report(folder, "finflate", 0), "a saved slow input passed"
  doAssert report(folder, "fdeflate", 0), "the other target's input counted"
  doAssert not report(folder, "fdeflate", 1), "exit code 1 passed"
  removeDir(folder)
