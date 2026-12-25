## The parts of tools/fuzz.nim that need no clang: the run time it accepts, the limits it
## passes to libFuzzer and which runs count as failed.
##
## Seen to fail: without `result < 1` in `seconds`, "0 s was accepted"; without
## `inputs.len == 0` in `report`, "a saved slow input passed"; without `code == 0` there,
## "exit code 1 passed"; without `args.len > 1` in `seconds`, "1 2 s was accepted"; with
## `-report_slow_units=11`, "slow units are not reported at the timeout"; without the
## memory limit in `limits`, "the replay lacks the memory limit"; without the target in
## `Targets`, "fpieces is not a target" and "fdeflater is not a target".

import std/[assertions, os, strutils, tempfiles]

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
    doAssert not accepted, args.join(" ") & " s was accepted"

block limits_passed:
  for target in ["fdeflate", "fdeflater", "finflate", "fpieces"]:
    let flags = runFlags(target).split(' ')
    doAssert "-timeout=10" in flags
    doAssert "-report_slow_units=10" in flags,
      "slow units are not reported at the timeout"
  # An unknown name gets the common flags: only its own setting shows it is run.
  doAssert "-max_len=4096" in runFlags("fpieces").split(' '), "fpieces is not a target"
  doAssert "-max_len=512" in runFlags("fdeflater").split(' '),
    "fdeflater is not a target"
  let command = replay("dir", "fdeflate", "input").split(' ')
  doAssert "-timeout=10" in command
  doAssert "-rss_limit_mb=1024" in command, "the replay lacks the memory limit"
  doAssert "-rss_limit_mb=1024" in runFlags("fdeflate").split(' ')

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
