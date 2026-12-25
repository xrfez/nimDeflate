## libFuzzer target for compressing in pieces: `initDeflater`, `feed` and `flush` for raw
## Deflate, zlib and gzip. The first 10 bytes give the format, the level, how `final` comes
## and the sizes of the pieces of input and of the output room. One bit in them asks for
## flushes; 8 bytes more then say where they come and what room each call of `flush` gets
## (`probeDeflater` in tests/utils/deflaterprobe.nim lists all). The rest stands for the
## data (`expand`).
##
## `nim fuzz [SECONDS]`, run from the package root, builds this target, seeds it and runs
## it (tools/fuzz.nim holds the flags, the seeds and the limits). A finding fails the run.
##
## `-d:fuzzStandalone` builds a program that replays the files named by its arguments
## without libFuzzer, here with the same sanitizers. W is a writable scratch directory
## and INPUT a saved file:
##
##   nim c --path:src --cc:clang --panics:on -d:fuzzStandalone -d:useMalloc -d:noSignalHandler \
##     -g -d:release --passC:"-fsanitize=address,undefined -fno-sanitize-recover=undefined" \
##     --passL:"-fsanitize=address,undefined" -o:"$W/replay" tests/fuzz/fdeflater.nim
##   "$W/replay" INPUT
##
## tests/tfuzzdeflater.nim exercises the same probe deterministically.

when defined(fuzzStandalone):
  import std/[cmdline, syncio]

import ../utils/deflaterprobe

proc initialize(
    argc: ptr cint, argv: ptr cstringArray
): cint {.cdecl, exportc: "LLVMFuzzerInitialize", raises: [].} =
  {.emit: "N_CDECL(void, NimMain)(void); NimMain();".}
  result = 0

proc testOneInput(
    data: ptr UncheckedArray[byte], size: csize_t
): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
  probeDeflater(data.toOpenArray(0, int(size) - 1))
  result = 0

when defined(fuzzStandalone):
  stderr.write "StandaloneFuzzTarget: running " & $paramCount() & " inputs\n"
  for i in 1 .. paramCount():
    var buf = readFile(paramStr(i))
    discard testOneInput(cast[ptr UncheckedArray[byte]](cstring(buf)), csize_t(buf.len))
