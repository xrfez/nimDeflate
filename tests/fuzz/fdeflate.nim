## libFuzzer target for the compressor. The first byte gives the level, the second
## how far the rest is repeated and at what distance (see `probeDeflate`).
##
## Build from the package root, with W set to a writable scratch directory.
##
##   nim c --path:src --cc:clang --panics:on --noMain:on -d:noSignalHandler -d:useMalloc -g \
##     -d:release --passC:"-fsanitize=fuzzer,address,undefined -fno-sanitize-recover=undefined" \
##     --passC:"-fno-sanitize-coverage=trace-cmp" \
##     --passL:"-fsanitize=fuzzer,address,undefined" -o:"$W/fdeflate" tests/fuzz/fdeflate.nim
##   mkdir -p "$W/corpus"
##   printf '\006\000the cat sat on the mat' > "$W/corpus/text"
##   printf '\001\016\000' > "$W/corpus/run"
##   printf '\011\331' > "$W/corpus/far"
##   "$W/fdeflate" -max_len=4096 -len_control=0 -max_total_time=300 -rss_limit_mb=1024 "$W/corpus"
##
## A sanitizer report ends the run. Comparison tracing is off: in the match search it costs most of the speed.
##
## `-d:fuzzStandalone` builds a program that replays the files named by its arguments
## without libFuzzer:
##
##   nim c --path:src --panics:on -d:fuzzStandalone -o:"$W/replay" tests/fuzz/fdeflate.nim
##   "$W/replay" "$W/corpus/text"
##
## tests/tfuzzdeflate.nim exercises the same probe deterministically.

when defined(fuzzStandalone):
  import std/[cmdline, syncio]

import ../utils/deflateprobe

proc initialize(
    argc: ptr cint, argv: ptr cstringArray
): cint {.cdecl, exportc: "LLVMFuzzerInitialize", raises: [].} =
  {.emit: "N_CDECL(void, NimMain)(void); NimMain();".}
  result = 0

proc testOneInput(
    data: ptr UncheckedArray[byte], size: csize_t
): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
  probeDeflate(data.toOpenArray(0, int(size) - 1))
  result = 0

when defined(fuzzStandalone):
  stderr.write "StandaloneFuzzTarget: running " & $paramCount() & " inputs\n"
  for i in 1 .. paramCount():
    var buf = readFile(paramStr(i))
    discard testOneInput(cast[ptr UncheckedArray[byte]](cstring(buf)), csize_t(buf.len))
