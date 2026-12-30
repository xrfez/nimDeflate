# Deflate benchmark

From the checkout root, run `nim bench` with Python 3.9 or newer available as
`python3`. Nim builds in release mode. The benchmark loads C zlib at run time
(`libz.so.1` on Linux, `libz.1.dylib` or `libz.dylib` on macOS, `zlib1.dll` or
`zlib.dll` on Windows). To include zippy, supply its source path.
With Valgrind installed, `--ir` adds Cachegrind instruction counts for both sides.

```sh
nim bench
nim bench -- --ir
nim bench -d:zippy --path:/path/to/zippy/src
```

The `--` separator forwards `--ir` past Nim's compiler option parser.

The fixed-seed inputs are 2 MiB of generated text, a 4 MiB table of eight
random-walk float32 columns, 1 MiB of noise, 4 MiB of zeros, 20,000 independent
128-byte text records and 64 KiB of text. Python generates the original records
and level-6 streams. Both sides decode the same streams. For `inflateInto` and
`gunzipInto`, zlib writes into the same reusable buffer as nimDeflate. For
`inflate` and `gunzip`, zlib allocates a fresh buffer for each record, sized to
the same output limit. Compression rows allocate output per record and report
total zlib-format bytes and time at levels 1, 6 and 9.

The `gunzip`, `gunzipInto` and `gzip` rows use the gzip format, whose checksum
is CRC-32 where zlib's is Adler-32. Each record is one gzip member, and `gzip`
compresses at level 6. The targets match those of `inflate`, `inflateInto` and
`deflate-6`.

For each row, one zlib stream is made before the clock starts and freed after
the last round. Between records it is only reset, with `inflateReset` or
`deflateReset`, as a careful C program does. The clock counts that reset, the
work on the record and, where a row has one, the fresh output buffer.
nimDeflate's calls keep nothing between records: each sets up its tables, and
allocates its output unless the caller gives a buffer, inside the clock.
The rows where zlib gains by this:

- Tiny compression (`deflate-1`, `deflate-6`, `deflate-9` and `gzip`) gains most.
  A program that calls zlib's `compress` for each record pays for a new stream
  each time, a cost these rows leave out. It shows in time far more than in
  instructions.
- In `inflate` and `gunzip`, zlib also gets a buffer of the exact decoded size,
  while nimDeflate grows its buffer without a `sizeHint`. On `text64` that
  growth accounts for about 10% of nimDeflate's instructions in `inflate`
  and 8% in `gunzip`.
- In `inflateInto` and `gunzipInto`, both sides reuse one buffer, and the kept
  stream saves zlib little.

Before timing a row, the benchmark checks every side's output against the
original records, length included. Every stream decoded by nimDeflate during
these checks must return `isOk` and give back the original bytes. The zippy
column is checked the same way. A failed check stops the run with exit code 1
and names the row, the side, and the cause. A failed decode names the record and
status, for example `check failed: text64 gzip, zlib side: record 0 returned isBadChecksum`.

Times are milliseconds per batch. Each row discards a warmup and takes the
fastest of ten rounds per implementation. nimDeflate and C zlib take turns
in the same process. Ratios divide nimDeflate by zlib. The target is the time
and size, beside zlib's, that this library aims for. It allows up to 1.2× for
decode (1.0× for tiny parity) and up to 1.5× in time and 1.005× in output size
for encode. A target column marks each row met or missed, and one line under the
table says how many rows miss it. Misses are reported without affecting the exit
code.

On a busy machine, rerun close ratios before reading them as changes.
`--ir` runs more slowly. For each side, it subtracts a setup-only run from
a one-batch run and reports the ratio as `Ir x`. Compare instruction counts on
the same toolchain and input. Copy and clear instructions can contribute many
counted iterations per machine instruction.

`outside %` estimates the share of zlib's instruction count spent outside
zlib. A third worker runs the same loop with stubs for reset and compression
or decompression. The column gives 100 times that worker's count divided by
the zlib worker's count. The benchmark names the row and exits with code 1
if the share exceeds 1% for `inflateInto` or `gunzipInto` (reused buffer)
or 2% for the other rows (fresh buffer).

On the tiny compression rows, clearing one table per 128-byte record accounts
for over half of each side's instructions. Cachegrind counts each byte cleared,
so the table sizes strongly influence `Ir x`.

## Compressing in pieces

A second table compares `initDeflater` and `feed` with `deflate` at levels 1 and 6, both
writing zlib streams. `pieces-1` and `pieces-6` pass the input and take the output 64 KiB
at a time, the rows marked `4K` 4 KiB at a time. The input lies in memory and the output
buffer is reused, so no file is read or written. Before the timing, each stream must
decode to its original and have the bytes of `deflate`.

The three ways take turns in each round, and `Time x` divides the time in pieces by that
of the whole-buffer call. The target is 1.1× with 64 KiB, or 1.5× for zeros, which come
out almost empty. With 4 KiB there is none. A line under the table counts the misses.
`--ir` adds the instructions in pieces and `Ir x`, their ratio to the whole-buffer call's.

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

| Input | Row | Pieces ms | Whole ms | Time x | Target | Ir x |
| --- | --- | ---: | ---: | ---: | --- | ---: |
| text | pieces-1 | 30.431 | 31.977 | 0.952 | met | 1.025 |
| text | pieces-1 4K | 31.590 | 31.977 | 0.988 | none | 1.018 |
| text | pieces-6 | 182.906 | 185.965 | 0.984 | met | 1.007 |
| text | pieces-6 4K | 184.312 | 185.965 | 0.991 | none | 1.005 |
| floats | pieces-1 | 188.786 | 191.982 | 0.983 | met | 1.013 |
| floats | pieces-1 4K | 190.581 | 191.982 | 0.993 | none | 1.008 |
| floats | pieces-6 | 208.849 | 203.369 | 1.027 | met | 1.012 |
| floats | pieces-6 4K | 214.881 | 203.369 | 1.057 | none | 1.007 |
| noise | pieces-1 | 43.009 | 41.165 | 1.045 | met | 1.011 |
| noise | pieces-1 4K | 43.368 | 41.165 | 1.053 | none | 1.005 |
| noise | pieces-6 | 42.447 | 40.069 | 1.059 | met | 1.011 |
| noise | pieces-6 4K | 39.305 | 40.069 | 0.981 | none | 1.005 |
| zeros | pieces-1 | 4.665 | 3.938 | 1.185 | met | 1.356 |
| zeros | pieces-1 4K | 5.367 | 3.938 | 1.363 | none | 1.291 |
| zeros | pieces-6 | 22.878 | 22.712 | 1.007 | met | 1.072 |
| zeros | pieces-6 4K | 20.377 | 22.712 | 0.897 | none | 1.059 |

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
| flat drawing | 82.93 | 83.98 | 85.11 | 89.60 | 71.66 | 76.03 | 99.85 | 99.90 |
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
