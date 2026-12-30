# Deflate benchmark

From the checkout root, run `nim bench` with Python 3.9 or newer available as
`python3`. Nim builds in release mode. The benchmark loads C zlib at run time
(`libz.so.1` on Linux, `libz.1.dylib` or `libz.dylib` on macOS, `zlib1.dll` or
`zlib.dll` on Windows).
With Valgrind installed, `--ir` adds Cachegrind instruction counts for both sides.
The optional zippy and qippy columns show times and compressed sizes, with each
package at the level the row names, for readers choosing a library.

```sh
nim bench
nim bench -- --ir
nim bench -d:avx2 -- --ir
nim bench -d:zippy --path:/path/to/zippy/src
nim bench -d:qippy --path:/path/to/qippy/src
```

The `--` separator forwards `--ir` past Nim's compiler option parser. The
`-d:avx2` and `--define:avx2` options both pass `-march=x86-64-v3` to the
C compiler and report a message if the CPU lacks the required features. The
build label follows the C compiler's `__AVX2__` macro. Both builds use the system
zlib. The benchmark prints its toolchain, CPU, logical processor count, UTC
date, source commit and starting load before the rows. It prints the ending
load last. The commit gets a `(modified)` suffix when tracked files have changes.

In a public repository on GitHub, open **Actions → Deflate benchmark → Run
workflow**, select a branch, and start the run. Open the run's **Summary** to
read both tables or download the **deflate-benchmark** artifact for the text
files. The two builds run in order on one GitHub-hosted Linux runner with
Cachegrind enabled. The ordinary build includes zippy and qippy from pinned
commits. Each completed table goes to the summary as soon as its build
finishes. The job uploads available output unless it is cancelled.

The fixed-seed inputs are 2 MiB of generated text, a 4 MiB table of eight
random-walk float32 columns, 1 MiB of noise, 4 MiB of zeros, 20,000 independent
128-byte text records and 64 KiB of text. Python generates the records and
level-6 streams. Both sides decode those same streams. Compression reports
total bytes and time at levels 1, 6 and 9 for zlib and level 6 for gzip.
Each gzip record is one member.

For each row, C zlib initializes one stream before timing and frees it after
the last round. Timing includes `inflateReset` or `deflateReset` per record,
processing, and any per-record output allocation. nimDeflate initializes
its state per record inside the clock. The whole-buffer C zlib rows make
one `Z_FINISH` call per record. Compression uses memory level 8 and the
default strategy.

- `inflateInto` and `gunzipInto` reuse an output buffer on both sides.
- For `inflate` and `gunzip`, C zlib allocates the exact decoded size each time.
  nimDeflate grows its output without a `sizeHint`. On `text64`, growth accounts
  for about 10% of nimDeflate's `inflate` instructions and 8% of `gunzip`'s.
- Compression allocates output per record. C zlib sizes its buffer with
  `deflateBound`. nimDeflate starts with room for up to 65,535 input bytes
  plus framing overhead and grows its buffer as needed.
- zippy and qippy have no call that writes into the caller's buffer, so they
  allocate a string per record in every row, `inflateInto` and `gunzipInto`
  included. They also write a file name of random length into each gzip header,
  so their `gzip` sizes differ from run to run.

In a Cachegrind run on 1,000 of the fixed-seed 128-byte `tiny` records,
initializing and freeing a C zlib stream for each record increased zlib's
instruction count by 61% for `deflate-6`, 62% for `deflate-1`, and 3% for
`inflate`, compared with resetting one stream. The whole-buffer calls and
output buffer sizing were the same in both runs.

Before timing a row, the benchmark checks each side's output against the
original records, including length and decode status. A failed check exits
with code 1 and names the row, side and cause. Completed rows stay in the output.

Times are milliseconds for one pass over a batch. Each side uses the fastest
of three single passes to choose a fixed count for a sample of about 20 ms,
with at least one pass. A sample with zero passes or zero elapsed time fails
the run. Each row discards a warmup and keeps ten rounds per implementation,
with the implementations taking turns in the same process. The time columns
show the fastest round. `Time x` divides nimDeflate's fastest by C zlib's and
`Med x` its median by C zlib's. For the whole-buffer rows, the target allows
up to 1.2× for decode (1.0× for tiny parity) and up to 1.5× in time and 1.005×
in output size for encode. A row is `met` when both ratios are within its time
target and `missed` when both are over it. When they lie on different sides it
reads `not decided`.
The size limit is exact, and exceeding it marks the row `missed`. The line
below each table counts misses, which leave the exit code unchanged. A failed
correctness or instruction-count check, including a missing count, fails the run.

On a busy machine, rerun close ratios before reading them as changes.
`--ir` runs more slowly. For each side, it subtracts a setup-only run from
a one-batch run and reports the ratio as `Ir x`. Compare instruction counts on
the same toolchain and input. Copy and clear instructions can contribute many
counted iterations per machine instruction.

`outside %` is 100 times the instruction count of the `runZlib` loop with
stubbed calls, divided by the count with real calls. For piece decode, the
stubs replay the real calls' input and output progress. The estimate covers
the loop and misses work inside the bound reset and step calls, work around
`runZlib`, and loop work that depends on bytes the stubs leave unwritten.
The benchmark names the row and exits with code 1 above 1% for rows that reuse
an output buffer or above 2% for rows that allocate output per record.

## Decompressing in pieces

`inflate 64K` and `inflate 4K` run `initInflater` and `feed` beside C zlib's
`inflate`. Both decoders receive the same zlib streams in pieces of the named
size and reuse an output buffer of that size. Each offers more input after
consuming the current piece. C zlib uses `Z_NO_FLUSH` and resets its stream
between records. Output is checked before timing and the timed loop counts
bytes written without keeping them.

`Whole x` divides nimDeflate's piece decode time by its whole-buffer `inflate`
time for the same batch, and the `Med x` beside it does so with the medians.
That ratio sets the 64 KiB target at 1.2× for compressed data and 1.5× for
`noise`, which uses stored blocks. The 4 KiB rows report the ratio without a
target. `Time x` and `Ir x` compare the two piece decoders, and `outside %`
uses the 1% reused-buffer limit.

## Compressing in pieces

A second table compares `initDeflater` and `feed` with `deflate` at levels 1 and 6, both
writing zlib streams. `pieces-1` and `pieces-6` pass the input and take the output 64 KiB
at a time, the rows marked `4K` 4 KiB at a time. The input lies in memory and the output
buffer is reused, so no file is read or written. Before the timing, each stream must
decode to its original and have the bytes of `deflate`.

The three ways take turns in each round. `Time x` divides the time in pieces by
that of the whole-buffer call, and `Med x` does the same with the medians. The
target is 1.1× with 64 KiB, or 1.5× for zeros, which come out almost empty. With
4 KiB there is none. A line under the table counts the misses. `--ir` adds the
instructions in pieces and `Ir x`, their ratio to the whole-buffer call's.

The table leaves out the two inputs that fit in one buffer of 64 KiB.
Made a stream of its own each, the 20,000 records of 128 bytes took about 1.4 times as long
with 64 KiB buffers as with `deflate`, at both levels, and 2.25 times the instructions at
level 1 (2.24 at level 6), so compress small inputs with the whole-buffer calls. Here
`deflate` allocates and returns its stream for each record, while the run in pieces reuses
its output buffer. These are the middle two of four runs, each the fastest of ten rounds, on
the machine below at a load average of 67 to 88: 1.39 at level 1 and 1.41 at level 6.

The figures below were measured with `nim bench -- --ir` on a Ryzen 9 3950X (16 cores,
32 threads) under Linux with Nim 2.4.4. The load average was 88 at the start and 108 at
the end. Read the times as rough. The instruction counts do not depend on
the load.

| Input | Row | Pieces ms | Whole ms | Time x | Ir x |
| --- | --- | ---: | ---: | ---: | ---: |
| text | pieces-1 | 30.431 | 31.977 | 0.952 | 1.025 |
| text | pieces-1 4K | 31.590 | 31.977 | 0.988 | 1.018 |
| text | pieces-6 | 182.906 | 185.965 | 0.984 | 1.007 |
| text | pieces-6 4K | 184.312 | 185.965 | 0.991 | 1.005 |
| floats | pieces-1 | 188.786 | 191.982 | 0.983 | 1.013 |
| floats | pieces-1 4K | 190.581 | 191.982 | 0.993 | 1.008 |
| floats | pieces-6 | 208.849 | 203.369 | 1.027 | 1.012 |
| floats | pieces-6 4K | 214.881 | 203.369 | 1.057 | 1.007 |
| noise | pieces-1 | 43.009 | 41.165 | 1.045 | 1.011 |
| noise | pieces-1 4K | 43.368 | 41.165 | 1.053 | 1.005 |
| noise | pieces-6 | 42.447 | 40.069 | 1.059 | 1.011 |
| noise | pieces-6 4K | 39.305 | 40.069 | 0.981 | 1.005 |
| zeros | pieces-1 | 4.665 | 3.938 | 1.185 | 1.356 |
| zeros | pieces-1 4K | 5.367 | 3.938 | 1.363 | 1.291 |
| zeros | pieces-6 | 22.878 | 22.712 | 1.007 | 1.072 |
| zeros | pieces-6 4K | 20.377 | 22.712 | 0.897 | 1.059 |

## Compression sizes by input kind

Run `nim bench -- --sizes` with Python 3.8 or newer to compare compression
sizes at levels 1 to 6, 8 and 9. Each cell is 100 times nimDeflate's total bytes
divided by Python zlib's total bytes over the same three fixed seeds. For both
encoders, Python zlib must decode each stream to its original bytes.
If `python3` is missing, the benchmark prints a message and exits with code 1.

A total more than 0.5% larger than zlib's carries a mark. `+` means that it is
within the limit accepted for that kind at that level. `*` is a miss: the total
is over its limit, or the kind has none at that level. The last line counts
both.

| Kind | Levels | Accepted up to |
| --- | --- | ---: |
| Float32 columns | 6, 9 | 0.59% |
| Float64 table | 4, 5 | 4% |
| Float64 table | 6 | 0.59% |
| Float64 table | 8 | 1.23% |
| Float64 table | 9 | 0.85% |
| STL triangles | 6, 8 | 1.5% |
| CSV, integers as text, DNA random, DNA repeats, records 24B | 3 | 4% |

At level 3 these kinds are accepted so that the level stays fast: searching
further would cure them and slow other data. Where the size matters, a higher
level gives a smaller output.

The float32 columns and the STL triangles have a limit because they were about
that much larger than zlib's when it was set, and the change tried against it
made other data larger: noisy 8-bit images for the columns, some other 3D models
and tables of decimal numbers for the triangles. On these inputs both are within
0.5% today.

The float64 table is over 0.5% at some levels, and a change that would shrink it
makes other data larger or compression slower.

The list is `ACCEPTED` in `bench/sizes.py`; an entry naming a kind or level that
the table does not have is an error.

To compare two builds, use the same TSV path with both builds.

```sh
nim bench -- --sizes .scratch/sizes.tsv
# Build or check out the other revision.
nim bench -- --sizes .scratch/sizes.tsv
```

When the TSV exists, each level gains a change column relative to nimDeflate's
previous byte count. A positive change means the new stream total is larger.
The TSV records both encoders' byte totals, the size percentage, the target
mark (0 within 0.5%, 1 a miss, 2 accepted) and any change percentage. Each
successful run replaces the TSV with the current measurements. Keep a copy if
you want to compare several builds against the same baseline. The TSV's folder
must already exist, and each nimDeflate byte count in an existing TSV must be
positive. A TSV without one of the measured levels is refused, and the message
names the first missing column.

`python3 bench/test_sizes.py` checks the size script itself: the 0.5% mark, the
accepted limits, the round trip of each stream, and how a table is read or
refused. Run it after changing `bench/sizes.py`; it needs no Nim build.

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

The sizes as % of zlib's, with zlib 1.2.13:

| Kind | L1 | L2 | L3 | L4 | L5 | L6 | L8 | L9 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| text | 94.10 | 94.47 | 95.74 | 98.26 | 98.85 | 99.81 | 99.93 | 99.93 |
| float32 columns | 100.00 | 100.01 | 100.00 | 100.00 | 100.00 | 100.00 | 100.00 | 100.00 |
| float64 table | 93.70 | 93.42 | 93.15 | 100.58+ | 103.78+ | 100.59+ | 101.23+ | 100.85+ |
| noise | 100.00 | 100.00 | 100.00 | 100.00 | 100.00 | 100.00 | 100.00 | 100.00 |
| zeros | 22.31 | 22.31 | 22.31 | 100.00 | 100.00 | 100.00 | 100.00 | 100.00 |
| terrain fine | 99.55 | 99.86 | 99.97 | 99.95 | 99.99 | 99.99 | 99.99 | 99.99 |
| terrain rough | 99.69 | 99.94 | 100.00 | 99.97 | 100.00 | 100.00 | 100.00 | 100.00 |
| audio stereo | 99.98 | 99.99 | 99.99 | 100.00 | 100.00 | 100.00 | 100.00 | 100.00 |
| RGBA fine | 100.29 | 100.08 | 100.00 | 100.00 | 100.00 | 100.00 | 100.00 | 100.00 |
| RGBA rough | 100.17 | 100.04 | 100.00 | 100.00 | 100.00 | 100.00 | 100.00 | 100.00 |
| gray8 fine | 100.02 | 99.93 | 99.94 | 99.96 | 99.97 | 99.97 | 99.97 | 99.97 |
| gray8 rough | 100.06 | 99.97 | 99.97 | 100.00 | 100.00 | 100.00 | 100.00 | 100.00 |
| flat drawing | 82.93 | 83.98 | 85.35 | 89.60 | 71.66 | 76.03 | 99.85 | 99.90 |
| mask 4 values | 84.73 | 88.12 | 98.12 | 87.62 | 91.83 | 99.99 | 99.32 | 99.85 |
| JSON | 94.69 | 96.08 | 98.39 | 96.89 | 100.16 | 99.95 | 99.95 | 99.93 |
| XML | 91.90 | 90.51 | 89.02 | 92.10 | 93.04 | 99.93 | 99.97 | 99.97 |
| log lines | 91.71 | 92.19 | 94.47 | 93.98 | 100.24 | 99.96 | 99.95 | 99.95 |
| CSV | 98.66 | 99.16 | 103.74+ | 97.52 | 97.10 | 99.93 | 99.93 | 99.93 |
| integers as text | 99.27 | 99.79 | 101.86+ | 98.73 | 98.61 | 99.95 | 99.95 | 99.95 |
| base64 | 99.97 | 99.99 | 99.99 | 100.00 | 100.00 | 100.00 | 100.00 | 100.00 |
| hex | 99.95 | 100.07 | 100.00 | 99.95 | 99.94 | 99.94 | 99.94 | 99.94 |
| DNA random | 96.89 | 98.52 | 100.52+ | 98.24 | 98.98 | 100.00 | 99.94 | 99.94 |
| DNA repeats | 97.15 | 98.72 | 103.84+ | 95.70 | 93.21 | 100.00 | 99.64 | 99.67 |
| 2-letter noise | 84.71 | 86.28 | 85.32 | 96.57 | 96.90 | 100.00 | 100.00 | 99.98 |
| records 32B | 98.63 | 99.20 | 99.75 | 99.61 | 99.38 | 99.93 | 99.99 | 99.99 |
| records 24B | 99.43 | 99.65 | 100.94+ | 98.27 | 98.83 | 99.93 | 100.00 | 100.00 |
| STL triangles | 79.78 | 80.41 | 82.49 | 91.60 | 95.32 | 98.06 | 100.13 | 100.02 |
| PDF operators | 95.67 | 97.10 | 99.63 | 98.99 | 99.46 | 99.99 | 99.98 | 99.98 |
| int32 indices | 96.86 | 97.26 | 99.37 | 99.20 | 99.98 | 99.98 | 100.00 | 100.00 |

No pair is a miss. Ten of the 232 are accepted: the float64 table at levels 4,
5, 6, 8 and 9, and at level 3 CSV, integers as text, DNA random, DNA repeats and
records 24B.
