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

The `gunzip`, `gunzipInto` and `gzip` rows are the gzip format, whose checksum
is CRC-32 where zlib's is Adler-32. Each record is one gzip member, which Python
handles with `wbits=31`. The two decoding rows read Python's level-6 members,
and `gzip` compresses at level 6. They have the same targets as the rows for
`inflate`, `inflateInto` and `deflate-6`. Python's side of the `gzip` row goes
through `zlib.compressobj`, which adds some call overhead on the tiny records.

Before timing a row, the benchmark checks every side's output against the
original records, length included. Every stream decoded by nimDeflate during
these checks must return `isOk` and give back the original bytes. The zippy
column is checked the same way. A failed check stops the run with exit code 1
and names the row, the side, and the cause. A failed decode names the record and
status, for example `check failed: text64 gzip, zlib side: record 0 returned isBadChecksum`.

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

## Compression sizes by input kind

Run `nim bench -- --sizes` with Python 3.8 or newer to compare compression
sizes at levels 1, 6, 8 and 9. Each cell is 100 times nimDeflate's total bytes
divided by Python zlib's total bytes over the same three fixed seeds. For both
encoders, Python zlib must decode each stream to its original bytes. An
asterisk marks a total more than 0.5% larger than zlib's. The last line counts
the marked kind and level pairs.

To compare two builds, use the same TSV path with both builds.

```sh
nim bench -- --sizes .scratch/sizes.tsv
# Build or check out the other revision.
nim bench -- --sizes .scratch/sizes.tsv
```

When the TSV exists, each level gains a change column relative to nimDeflate's
previous byte count. A positive change means the new stream total is larger.
The TSV records both encoders' byte totals, the size percentage, the target
mark and any change percentage. Each successful run replaces the TSV with
the current measurements. Keep a copy if you want to compare several builds
against the same baseline. The TSV's folder must already exist, and each
nimDeflate byte count in an existing TSV must be positive.

`python3 bench/test_sizes.py` checks the size script itself: the 0.5% mark, the
round trip of each stream, and how a table is read or refused. Run it after
changing `bench/sizes.py`; it needs no Nim build.

| Kind | Generated input |
| --- | --- |
| Text | Sentences drawn from a weighted vocabulary. |
| Float32 columns | Eight little-endian columns of random walks. |
| Float64 table | A time column and four little-endian stepped measurements. |
| Noise | Uniform random bytes. |
| Zeros | Four MiB of zero bytes per seed. |
| Terrain fine / rough | Two noise strengths on a 16-bit interpolated height map. |
| Audio stereo | Two 16-bit channels with periodic signals and noise. |
| RGBA fine / rough | Smooth color channels with two noise strengths and opaque alpha. |
| Gray8 fine / rough | Smooth 8-bit grayscale images with two noise strengths. |
| Flat drawing | Solid rectangles drawn over a uniform background. |
| Mask 4 values | Smooth regions quantized to four gray values. |
| JSON | Records with identifiers, names, coordinates, tags and scores. |
| XML | Repeated item elements and attributes. |
| Log lines | Timestamped requests with varying paths and status codes. |
| CSV | Eight columns of decimal values. |
| Integers as text | Space-separated decimal integers. |
| Base64 / hex | Uniform random bytes encoded as base64 or hexadecimal text. |
| DNA random / repeats | Random bases or repeated segments with substitutions and FASTA wrapping. |
| 2-letter noise | Uniform random choices between two bytes. |
| Records 32B / 24B | Fixed-width little-endian records with numeric fields. |
| STL triangles | Binary STL triangles over a height field. |
| PDF operators | Decimal coordinates and path drawing operators. |
| Int32 indices | Little-endian triangle indices into a grid. |
