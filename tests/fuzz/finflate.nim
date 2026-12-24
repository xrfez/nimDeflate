## libFuzzer target for gzip, zlib and raw Deflate. The low 12 bits of the first two
## bytes give the output buffer size in little-endian order. The rest is the stream.
##
## Build from the package root, with W set to a writable scratch directory.
##
##   nim c --path:src --cc:clang --panics:on --noMain:on -d:noSignalHandler -d:useMalloc -g \
##     -d:release --passC:"-fsanitize=fuzzer,address,undefined -fno-sanitize-recover=undefined" \
##     --passL:"-fsanitize=fuzzer,address,undefined" -o:"$W/finflate" tests/fuzz/finflate.nim
##   mkdir -p "$W/corpus"
##   printf '\001\000\113\004\000' > "$W/corpus/raw"
##   printf '\001\000\170\234\113\004\000\000\142\000\142' > "$W/corpus/zlib"
##   printf '\001\000\037\213\010\000\000\000\000\000\000\377\113\004\000\103\276\267\350\001\000\000\000' \
##     > "$W/corpus/gzip"
##   "$W/finflate" -max_len=16384 -max_total_time=30 "$W/corpus"
##
## `-d:fuzzStandalone` builds a program that replays the files named by its arguments
## without libFuzzer:
##
##   nim c --path:src --panics:on -d:fuzzStandalone -o:"$W/replay" tests/fuzz/finflate.nim
##   "$W/replay" "$W/corpus/zlib"
##
## tests/tfuzzinflate.nim exercises the same probe deterministically.

when defined(fuzzStandalone):
  import std/[cmdline, syncio]

import ../utils/inflateprobe

proc initialize(
    argc: ptr cint, argv: ptr cstringArray
): cint {.cdecl, exportc: "LLVMFuzzerInitialize", raises: [].} =
  {.emit: "N_CDECL(void, NimMain)(void); NimMain();".}
  result = 0

proc testOneInput(
    data: ptr UncheckedArray[byte], size: csize_t
): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
  probeInflate(data.toOpenArray(0, int(size) - 1))
  result = 0

when defined(fuzzStandalone):
  stderr.write "StandaloneFuzzTarget: running " & $paramCount() & " inputs\n"
  for i in 1 .. paramCount():
    var buf = readFile(paramStr(i))
    discard testOneInput(cast[ptr UncheckedArray[byte]](cstring(buf)), csize_t(buf.len))
