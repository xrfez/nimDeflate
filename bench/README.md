# Deflate benchmark

From the checkout root, run `nim bench` with Python 3.9 or newer available as
`python3`. Nim builds in release mode. To include zippy, supply its source path.
With Valgrind installed, `--ir` adds a Cachegrind instruction count for nimDeflate.

```sh
nim bench
nim bench -- --ir
nim bench -d:zippy --path:/path/to/zippy/src
```

The `--` separator forwards `--ir` past Nim's compiler option parser.

The fixed-seed inputs are 2 MiB of generated text, a 4 MiB table of eight
random-walk float32 columns, 1 MiB of noise, 4 MiB of zeros, 20,000 independent
128-byte text records and 64 KiB of text. Both Nim decoders use the same zlib
level-6 streams. `inflateInto` reuses a preallocated buffer and `inflate`
receives an exact output limit. `zlib.decompress` gives a fresh `bytes` for every
call, while `inflateInto` fills a buffer that is reused; the `inflate` row
allocates its output for each record, like zlib's row. Compression rows report
total zlib-format bytes and time at levels 1, 6 and 9.

Before any timing, each row checks every side's output against the original
records, length included. A decode must give back the original bytes; a
compressed stream, decoded by this library, must give back the original. The
zippy column is checked the same way. A mismatch stops the run with a line
naming the row and the side (for example
`check failed: text inflateInto, zlib side: record 0 differs from the original`)
and exits with code 1.

Times are milliseconds per batch. Each row discards a warmup and takes the
fastest of ten rounds per implementation, alternating the order of nimDeflate
and zlib. The tiny-stream zlib times include Python calls and subtract the fastest
matching loop over record lengths. Ratios divide nimDeflate by zlib. The target
is the time and size, beside zlib's, that this library aims for. It allows
up to 1.2× for decode (1.0× for tiny parity) and up to 1.5× in time and 1.005×
in output size for encode. A target column marks each row met or missed, and one
line under the table says how many rows miss it. Misses are reported without
affecting the exit code.

On a busy machine, rerun close ratios before reading them as changes.
`--ir` runs more slowly and subtracts a setup-only run from a one-batch run.
Compare instruction counts on the same toolchain and input. Copy and clear
instructions can contribute many counted iterations per machine instruction.

Tried on Linux x86-64 with Nim 2.4.2, Python 3.11.2, zlib 1.2.13,
zippy 0.10.20 and Valgrind 3.19.0.
