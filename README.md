# nimDeflate

A zlib and raw Deflate reader in plain Nim, for input that cannot be trusted

## Build

    nim nimRelease     # native, optimised build into bin/
    nim winRelease     # Windows .exe, cross-compiled with zig cc
    nim test           # the test suite

Dependencies are pinned in `atlas.lock`; fetch them with `atlas rep atlas.lock`.
