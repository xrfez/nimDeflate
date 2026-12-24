# Build configuration and task orchestrator for nimDeflate. Run tasks as `nim <task>`.
# -d:release is passed per task, never globally: a global define would make `nim test`
# and `nim nimDebug` release builds. Never use --incremental:on (segfaults on Nim 2.4.x).

import std/[os, strutils]

switch("outdir", "bin")

const
  main = "src/nimDeflate.nim"
  zigcc = "tools/zigcc"
  zig = " --cc:clang --clang.exe:" & zigcc & " --clang.linkerexe:" & zigcc & " "

task nimRelease, "Native host-optimised binary (march=native)":
  selfExec "c -d:release -d:danger --opt:speed --passC:-march=native " & main

task nimPortable, "Portable binary for baseline x86-64 CPUs, stripped":
  selfExec "c -d:release --opt:speed --passC:-march=x86-64 --passC:-mtune=generic --passL:-s " &
    main

task nimDebug, "Debug binary: symbols, line and stack traces":
  selfExec "c --debugger:native --lineTrace:on --stackTrace:on " & main

task zigRelease, "Native binary through zig cc (-O3, native CPU)":
  selfExec "c" & zig &
    "-d:release -d:danger --opt:speed --passC:-O3 --passC:-mcpu=native " & main

task zigPortable, "Portable binary through zig cc (baseline CPU, stripped)":
  selfExec "c" & zig & "-d:release --opt:speed --passC:-mcpu=baseline --passL:-s " & main

task zigDebug, "Debug binary through zig cc":
  selfExec "c" & zig & "--debugger:native " & main

task winRelease, "Cross-compile the Windows .exe with zig cc (no MinGW)":
  selfExec "c" & zig & "--os:windows --cpu:amd64 -d:release --opt:speed " &
    "--passC:'-target x86_64-windows-gnu' --passL:'-target x86_64-windows-gnu' " &
    "-o:bin/nimDeflate.exe " & main

proc argsAfter(task: string): string =
  # Everything after this task's name, for the program the task runs. test and asan
  # share the tester, so a name narrows either run and an unknown name fails the same way.
  result = ""
  var seen = false
  for i in 1 .. paramCount():
    let arg = paramStr(i)
    if seen:
      result.add " " & quoteShell(arg)
    elif cmpIgnoreStyle(arg, task) == 0:
      seen = true

task test, "Run the test suite (tests/t*.nim, in parallel; names narrow it)":
  selfExec "c -r --hints:off --warnings:off -o:tests/tester tests/tester.nim" &
    argsAfter("test")

task asan,
  "Run the tests under AddressSanitizer and UndefinedBehaviorSanitizer (clang; names narrow it)":
  # Without -fno-sanitize-recover an undefined behaviour is printed and the run still passes.
  # nimDeflateSanitize names this run. useMalloc and noSignalHandler alone do not.
  # Sanitizer flags follow the names, so a caller's --flags cannot drop them.
  selfExec "c -r --hints:off --warnings:off -o:tests/tester tests/tester.nim" &
    argsAfter("asan") & " " &
    "--flags:'--cc:clang -d:useMalloc -d:noSignalHandler -d:nimDeflateSanitize --debugger:native " &
    "--passC:-fsanitize=address,undefined --passC:-fno-sanitize-recover=undefined " &
    "--passC:-fno-omit-frame-pointer --passL:-fsanitize=address,undefined'"

task fuzz,
  "Fuzz the targets in tests/fuzz side by side (clang; SECONDS each, 60 by default)":
  selfExec "r --hints:off --warnings:off tools/fuzz.nim" & argsAfter("fuzz")

task fmt, "Format every Nim file with nph (only when no one is editing them)":
  exec "nph src tests tools"

task docs, "HTML documentation into htmldocs/":
  selfExec "doc --project --outdir:htmldocs " & main

task apidoc, "Write docs/api.md from the doc comments (tests/tpages.nim checks it)":
  selfExec "r --hints:off --warnings:off tools/apidoc.nim"

task depsStatus,
  "Each locked dependency: locked vs checked-out commit, mounts, local changes":
  selfExec "r --hints:off --warnings:off tools/deps.nim status"

task depsSync, "Check out every unmounted dependency at its locked commit":
  selfExec "r --hints:off --warnings:off tools/deps.nim sync"

task depsCheck, "nim.cfg, atlas.lock, the nimble file and deps/ agree":
  selfExec "r --hints:off --warnings:off tools/deps.nim check"

task bench, "Compare deflate and inflate with Python zlib":
  var flags, args = ""
  var seen, sizes = false
  for i in 1 .. paramCount():
    let arg = paramStr(i)
    if seen:
      if arg == "--sizes":
        sizes = true
      if sizes or arg == "--ir":
        args.add " " & quoteShell(arg)
      elif arg != "--":
        flags.add " " & quoteShell(arg)
    elif arg == "bench":
      seen = true
  selfExec "c -r -d:release --hints:off --path:src -o:bin/deflate-bench" & flags &
    " bench/bench.nim" & args
