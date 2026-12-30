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

## Speed measured

Intel Xeon Platinum 8573C ([December 30, 2026, `a6b63fe`](https://github.com/xrfez/nimDeflate/actions/runs/52713665550)).
Both processors used Nim 2.4.4, GCC 13.3.0, C zlib 1.3, zippy 0.10.20 and qippy 0.2.6.
`text` is 2 MiB, `text64` is 64 KiB, `floats` is 4 MiB of float32 columns, `noise`
is 1 MiB, and `tiny` is 20,000 records of 128 bytes each.

The ratio divides nimDeflate's time by C zlib's. Compressed bytes are shown in the same
library order as the times when zippy or qippy differs from nimDeflate by more than 1%.

| Input | Operation | nimDeflate ms | C zlib ms | zippy ms | qippy ms | nimDeflate / C zlib | Compressed bytes |
| --- | --- | ---: | ---: | ---: | ---: | ---: | --- |
| text | inflate | 3.777 | 5.625 | 3.462 | 1.979 | 0.672 | — |
| text | deflate-1 | 14.723 | 17.813 | 8.872 | 8.831 | 0.827 | 694,801 / 707,096 / 721,547 / 721,547 |
| text | deflate-6 | 153.798 | 116.994 | 57.084 | 58.636 | 1.315 | — |
| text | deflate-9 | 300.891 | 228.952 | 85.559 | 88.095 | 1.314 | — |
| text64 | inflate | 0.097 | 0.164 | 0.091 | 0.060 | 0.595 | — |
| text64 | deflate-1 | 0.438 | 0.511 | 0.286 | 0.287 | 0.857 | 22,062 / 22,396 / 22,550 / 22,550 |
| text64 | deflate-6 | 3.389 | 2.986 | 1.472 | 1.492 | 1.135 | — |
| text64 | deflate-9 | 5.830 | 5.258 | 2.077 | 2.105 | 1.109 | — |
| floats | inflate | 16.020 | 21.862 | 17.989 | 15.230 | 0.733 | — |
| floats | deflate-1 | 96.173 | 113.099 | 2.463 | 3.514 | 0.850 | 3,721,126 / 3,723,181 / 4,194,635 / 4,194,635 |
| floats | deflate-6 | 133.348 | 148.955 | 98.670 | 95.291 | 0.895 | 3,709,883 / 3,709,902 / 4,194,635 / 4,194,635 |
| floats | deflate-9 | 133.643 | 149.338 | 98.569 | 95.097 | 0.895 | 3,709,883 / 3,709,902 / 4,194,635 / 4,194,635 |
| noise | inflate | 0.114 | 0.337 | 0.220 | 0.073 | 0.339 | — |
| noise | deflate-1 | 12.159 | 19.150 | 0.573 | 0.853 | 0.635 | — |
| noise | deflate-6 | 27.308 | 19.878 | 22.551 | 21.701 | 1.374 | — |
| noise | deflate-9 | 27.392 | 19.879 | 22.564 | 21.837 | 1.378 | — |
| tiny | inflate | 45.280 | 46.419 | 70.976 | 74.266 | 0.975 | — |
| tiny | deflate-1 | 160.779 | 136.424 | 30.518 | 30.627 | 1.179 | 2,026,597 / 2,029,607 / 2,514,208 / 2,514,208 |
| tiny | deflate-6 | 169.701 | 143.365 | 147.144 | 148.373 | 1.184 | 2,022,469 / 2,024,829 / 2,480,213 / 2,480,213 |
| tiny | deflate-9 | 168.584 | 141.319 | 349.883 | 345.723 | 1.193 | — |

AMD EPYC 7763 ([December 30, 2026, `d086e7e`](https://github.com/xrfez/nimDeflate/actions/runs/52698651845)),
nimDeflate time divided by C zlib time. The dashes mark compression rows that predate
16-bit match positions.

| Input | inflate | deflate-1 | deflate-6 | deflate-9 |
| --- | ---: | ---: | ---: | ---: |
| text | 0.626 | 0.849 | 1.229 | 1.373 |
| text64 | 0.613 | — | — | — |
| floats | 0.884 | 0.878 | 0.937 | 0.940 |
| noise | 0.311 | 0.635 | 1.360 | 1.345 |
| tiny | 1.012 | — | — | — |

On the Xeon, zippy and qippy compress faster in every row except `tiny` at level 9.
They store the floats and produce larger streams on `tiny` at levels 1 and 6.
Qippy also decodes faster except on `tiny`, where both take more time than nimDeflate.
In the `text` `inflate` row, qippy takes 0.52 times nimDeflate's time on the Xeon and 0.65
on the EPYC.

On both processors nimDeflate's `inflate` decodes text, floats and noise in less time than
C zlib, and `deflate` compresses them in less time at level 1. C zlib compresses text and
noise in less time at levels 6 and 9 on both processors, and `tiny` at all three levels on
the Xeon.

These rows of the two runs read `missed` in the ordinary build:

- `tiny inflate 64K`, a new `Inflater` for every stream, takes 1.40 times the time of
  nimDeflate's whole-buffer `inflate` on the Xeon and 1.65 times on the EPYC; the target is 1.2.
  That is 1.44 and 1.79 times the time of C zlib, which only resets its stream.
- `zeros pieces-1` takes 1.55 times the time of nimDeflate's whole-buffer `deflate` on the
  Xeon and 1.53 times on the EPYC; the target is 1.5.
- `tiny inflate` takes 1.01 times C zlib's time on the EPYC; the target is 1.0.

The linked runs also have what the tables on this page leave out: the AVX2 build, the rows
`inflateInto`, `gunzip`, `gunzipInto` and `gzip`, the whole-buffer rows of `zeros`, decompressing
in pieces for inputs other than `text` and `noise`, and compressing in pieces on the EPYC.

## Benchmark inputs and timing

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
- The calls of zippy and qippy used here, `compress` and `uncompress`, return
  a fresh string per record in every row, `inflateInto` and `gunzipInto`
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

`Whole x` in the two runs [linked above](#speed-measured):

| Input | Row | Xeon 8573C | EPYC 7763 |
| --- | --- | ---: | ---: |
| text | inflate 64K | 1.096 | 1.176 |
| text | inflate 4K | 1.235 | 1.348 |
| noise | inflate 64K | 0.994 | 1.068 |
| noise | inflate 4K | 0.980 | 1.183 |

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
Made a stream of its own each, the 20,000 records of 128 bytes take 3.44 times the
instructions at level 1 with 64 KiB buffers that they take with `deflate`, and 3.24 times at
level 6, so compress small inputs with the whole-buffer calls. For up to 65,536 bytes those
clear tables half as large. Here `deflate` allocates and returns its stream for each record,
while the run in pieces reuses its output buffer.

These measurements are from the Intel Xeon Platinum 8573C run linked above.

| Input | Row | Pieces ms | Whole ms | Time x | Ir x |
| --- | --- | ---: | ---: | ---: | ---: |
| text | pieces-1 | 14.950 | 14.664 | 1.019 | 1.041 |
| text | pieces-1 4K | 14.969 | 14.664 | 1.021 | 1.030 |
| text | pieces-6 | 154.105 | 154.634 | 0.997 | 1.007 |
| text | pieces-6 4K | 154.058 | 154.634 | 0.996 | 1.005 |
| floats | pieces-1 | 95.804 | 96.231 | 0.996 | 1.023 |
| floats | pieces-1 4K | 95.801 | 96.231 | 0.996 | 1.015 |
| floats | pieces-6 | 132.674 | 133.087 | 0.997 | 1.014 |
| floats | pieces-6 4K | 132.924 | 133.087 | 0.999 | 1.009 |
| noise | pieces-1 | 12.167 | 12.257 | 0.993 | 1.028 |
| noise | pieces-1 4K | 12.172 | 12.257 | 0.993 | 1.013 |
| noise | pieces-6 | 27.299 | 27.436 | 0.995 | 1.011 |
| noise | pieces-6 4K | 27.291 | 27.436 | 0.995 | 1.005 |
| zeros | pieces-1 | 2.056 | 1.329 | 1.547 | 1.725 |
| zeros | pieces-1 4K | 2.071 | 1.329 | 1.559 | 1.602 |
| zeros | pieces-6 | 7.035 | 6.281 | 1.120 | 1.116 |
| zeros | pieces-6 4K | 7.067 | 6.281 | 1.125 | 1.095 |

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
| text | 97.88 | 94.47 | 95.74 | 98.26 | 98.85 | 99.81 | 99.93 | 99.93 |
| float32 columns | 100.00 | 100.01 | 100.00 | 100.00 | 100.00 | 100.00 | 100.00 | 100.00 |
| float64 table | 97.84 | 93.42 | 93.15 | 100.58+ | 103.78+ | 100.59+ | 101.23+ | 100.85+ |
| noise | 100.00 | 100.00 | 100.00 | 100.00 | 100.00 | 100.00 | 100.00 | 100.00 |
| zeros | 22.31 | 22.31 | 22.31 | 100.00 | 100.00 | 100.00 | 100.00 | 100.00 |
| terrain fine | 99.66 | 99.86 | 99.97 | 99.95 | 99.99 | 99.99 | 99.99 | 99.99 |
| terrain rough | 99.72 | 99.94 | 100.00 | 99.97 | 100.00 | 100.00 | 100.00 | 100.00 |
| audio stereo | 99.98 | 99.99 | 99.99 | 100.00 | 100.00 | 100.00 | 100.00 | 100.00 |
| RGBA fine | 100.33 | 100.08 | 100.00 | 100.00 | 100.00 | 100.00 | 100.00 | 100.00 |
| RGBA rough | 100.17 | 100.04 | 100.00 | 100.00 | 100.00 | 100.00 | 100.00 | 100.00 |
| gray8 fine | 100.06 | 99.93 | 99.94 | 99.96 | 99.97 | 99.97 | 99.97 | 99.97 |
| gray8 rough | 100.06 | 99.97 | 99.97 | 100.00 | 100.00 | 100.00 | 100.00 | 100.00 |
| flat drawing | 73.08 | 83.98 | 85.35 | 89.60 | 71.66 | 76.03 | 99.85 | 99.90 |
| mask 4 values | 80.74 | 88.12 | 98.12 | 87.62 | 91.83 | 99.99 | 99.32 | 99.85 |
| JSON | 97.13 | 96.08 | 98.39 | 96.89 | 100.16 | 99.95 | 99.95 | 99.93 |
| XML | 97.03 | 90.51 | 89.02 | 92.10 | 93.04 | 99.93 | 99.97 | 99.97 |
| log lines | 96.40 | 92.19 | 94.47 | 93.98 | 100.24 | 99.96 | 99.95 | 99.95 |
| CSV | 99.71 | 99.16 | 103.74+ | 97.52 | 97.10 | 99.93 | 99.93 | 99.93 |
| integers as text | 99.81 | 99.79 | 101.86+ | 98.73 | 98.61 | 99.95 | 99.95 | 99.95 |
| base64 | 99.97 | 99.99 | 99.99 | 100.00 | 100.00 | 100.00 | 100.00 | 100.00 |
| hex | 100.05 | 100.07 | 100.00 | 99.95 | 99.94 | 99.94 | 99.94 | 99.94 |
| DNA random | 99.06 | 98.52 | 100.52+ | 98.24 | 98.98 | 100.00 | 99.94 | 99.94 |
| DNA repeats | 99.18 | 98.72 | 103.84+ | 95.70 | 93.21 | 100.00 | 99.64 | 99.67 |
| 2-letter noise | 94.56 | 86.28 | 85.32 | 96.57 | 96.90 | 100.00 | 100.00 | 99.98 |
| records 32B | 98.95 | 99.20 | 99.75 | 99.61 | 99.38 | 99.93 | 99.99 | 99.99 |
| records 24B | 99.88 | 99.65 | 100.94+ | 98.27 | 98.83 | 99.93 | 100.00 | 100.00 |
| STL triangles | 84.90 | 80.41 | 82.49 | 91.60 | 95.32 | 98.06 | 100.13 | 100.02 |
| PDF operators | 98.72 | 97.10 | 99.63 | 98.99 | 99.46 | 99.99 | 99.98 | 99.98 |
| int32 indices | 97.44 | 97.26 | 99.37 | 99.20 | 99.98 | 99.98 | 100.00 | 100.00 |

No pair is a miss. Ten of the 232 are accepted: the float64 table at levels 4,
5, 6, 8 and 9, and at level 3 CSV, integers as text, DNA random, DNA repeats and
records 24B.
