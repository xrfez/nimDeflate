# Changelog

## Unreleased

- Added a [guide to reading and writing one ZIP entry](docs/guide/zip-entry.md).

## 0.7.2 (2026-12-30)

**Faster**

Time on an AMD EPYC 7763, 0.7.1 against this release
([all figures](bench/README.md#speed-measured)):

| Work | 0.7.1 ms | 0.7.2 ms |
| --- | ---: | ---: |
| compress 2 MiB of text, level 1 | 32.2 | 16.7 |
| compress 64 KiB of text, level 1 | 1.02 | 0.52 |
| compress 1 MiB of random bytes, level 1 | 33.3 | 13.8 |
| compress 4 MiB of zeros, level 6 | 18.8 | 8.1 |
| unpack 20,000 records of 128 bytes | 61.0 | 48.7 |
| the same with a new `Inflater` each | 105.9 | 80.3 |

- Text at level 6 takes about 3% less time; level 9 and unpacking large text take the same.
- Compressing takes fewer instructions: on text about 40% fewer at level 1, 20% at level 3 and
  7% at level 6; data that does not compress about 60% fewer at levels 1 to 3 and 7% fewer at
  level 6.
- Compressing 128 bytes takes about a third fewer instructions at levels 1, 6 and 9 alike: the
  whole-buffer calls now keep smaller tables for inputs up to 65,536 bytes.
- Decoding a stream of about a hundred bytes takes fewer instructions: `inflateInto` a fifth
  fewer, a new `Inflater` with `feed` more than a third fewer. Text of 64 KiB takes 4% fewer
  with `inflateInto`.

**What changes for you**

- Compressed bytes change at levels 1 to 3; those of levels 4 to 9 are the ones of 0.7.1.
  Level 1 remembers only the first and the last byte of a match longer than 4 bytes: text comes
  out about 4% larger than in 0.7.1, still 2% smaller than zlib's. The size of other data at
  level 1 changes by up to 12% either way, and none measured is more than 0.33% larger than
  zlib's. Levels 2 and 3 now index the first position of long runs, and levels 1 to 3 search
  data that does not compress in steps of up to 17 bytes.
- The words of `describe` for `isBadHeader`, `isBadBlockType` and `isBadStored` now also say
  that this may be the wrong decoder for the data: raw Deflate, zlib or gzip.

**Fixed**

- On Nim 2.2, the whole-buffer calls (`deflate`, `deflateRaw`, `gzip` and their `add...` forms)
  in a `const` could stop with `cannot 'importc' variable at compile time; c_memcpy`.

**Guides and tests**

- New guides: [read a .gz file line by line](docs/guide/gz-lines.md),
  [compress WebSocket messages](docs/guide/websocket.md) (`permessage-deflate`),
  [decode a whole HTTP body](docs/guide/http.md) and
  [send a gzip response](docs/guide/http-response.md).
- The large-file guide examples take file names from the command line and no longer write
  samples.
- The tests now also run with `--mm:arc`, `--mm:atomicArc` and `--mm:refc`, and built for
  `x86-64-v3`. With `--mm:refc`, `inflate`, `inflateRaw` and `gunzip` do not compile in a
  `const`, and a running `Deflater` has to be copied into a `var`, not a `let`
  ([limits](docs/limits.md#systems-and-nim-versions)).
- More than 4 GiB in one stream has now been tried with the calls that work in pieces, on
  64-bit Linux.

## 0.7.1 (2026-12-29)

Fixes calls with text that could run a function of your own program, and adds the
checksums of PNG, zip and zlib. If you use 0.6.0 or 0.7.0 with text, update. The compressed
bytes are those of 0.7.0, but for a `Deflater` that was never initialised.

- Fixed: a call with text could run a function of the program's own instead of the library's,
  without an error, if the program had one of the same name for bytes. If it imported that
  function, the call could fail to compile instead. Since 0.6.0 this concerned every call that
  takes text. Such a call could also use the program's own `len`, `high` or `toOpenArrayByte`.
  Appending with `addDeflate`, `addDeflateRaw` or `addGzip` to a `string` could use its own
  `add`, `len`, `min` or `@`, and to a `seq[byte]` its own `len` or `@`, from bytes too.
  Appending bytes to a `string` was concerned before 0.6.0 as well.
- A `Deflater` that `initDeflater` did not make, as `var s: Deflater`, now does what
  `initDeflater(dfRaw)` does: raw Deflate at level 6. Before, it wrote raw Deflate at level 0,
  which does not compress.
- `crc32` and `adler32` compute the checksums of PNG, zip and zlib, of bytes or text, in one
  call or going on from the checksum of the bytes before. They work in a `const`.
  A program that also imports another function `crc32` or `adler32` that takes an
  `openArray[byte]` gets an "ambiguous call" for `crc32(data)` or `adler32(data)`; it
  writes `nimDeflate.crc32(data)` or `nimDeflate.adler32(data)`.
- A compression level that is not 0 to 9 now stops the program in a `-d:danger` build too, with
  a `RangeDefect` that says "level is 10, not 0 to 9". Before, such a build wrote a stream that
  no decoder accepts, or crashed. This holds for every call that takes a level.
- New guide: [write a PNG file or a PDF stream](docs/guide/png.md).

## 0.7.0 (2026-12-25)

Compresses files larger than memory, runs on Nim 2.2, and unpacks and compresses
some kinds of data faster. Compressed bytes can differ from 0.6.0 at levels 1 to 3;
every other level gives the same.

- `initDeflater` and `feed` compress to raw Deflate, zlib or gzip a buffer at a time, so
  input and output can be larger than memory. The bytes are those of `deflateRaw`,
  `deflate` or `gzip` at the same level, however the input is cut. Input is bytes or text.
  `flush` hands out everything compressed so far, for a connection whose other side waits.
  A `Deflater` holds about 560 KB, or 200 KB at level 0. In a `const` it needs Nim 2.4.
  See [Compress a large file](docs/guide/compress-large.md). These calls are new and may
  still change before 0.9; more than 4 GiB in one stream has not been tried yet.
- Nim 2.2.0 or newer is enough, down from 2.4.2. Decoding in a `const` still needs Nim 2.4.
- Levels 1 to 3 compress a short pattern repeated for more than 64 bytes faster: zeros about
  four times as fast, narrow areas of one RGB color up to twice as fast, wide ones more.
- `gunzip`, `inflate` and `inflateRaw` are faster on data that did not compress,
  with about half the peak memory, not counting the input.
- Streams of about 128 bytes unpack about 15% faster.
- New guides: [uploads from strangers](docs/guide/uploads.md),
  [HTTP bodies](docs/guide/http.md) and [moving from zippy or qippy](docs/guide/from-zippy.md).
  [Stability](docs/stability.md) says what a new version may change.

## 0.6.0 (2026-12-25)

Unpacks files larger than memory, accepts text wherever it takes bytes, and
fixes a memory fault when a buffer is appended to itself. Compressed bytes
differ from 0.5.0.

### Fixed

- `addDeflate`, `addDeflateRaw` and `addGzip` could read freed memory when the
  source was the target or a slice of it, as in `addGzip(s, s)`. The
  documentation forbade such calls. They now copy the input first and
  are safe.

### New

- Every call that takes bytes as input also takes a `string`, a slice of one,
  or an array or `seq` of `char`. `gzip("hello")` and
  `gunzip(readFile("a.gz"), limit = n)` compile, and `toString` gives a result
  as a `string`.
- `initInflater` and `feed` unpack raw Deflate, zlib and gzip a buffer at a time
  under an output limit, so a file or stream can be larger than memory.
  `status` is never `isOk` before the end, and `ok` reports a finished,
  verified stream. See [Unpack a large file](docs/guide/large-files.md).
- Guides for each task, a page on what each status means, and a reference
  of every call are all reached from [docs/index.md](docs/index.md).
- [contrib/devcontainer](contrib/devcontainer) provides a container to build
  and test in without installing Nim, for an editor or for Docker alone.

### Changed

- A call needs an explicit type when it is stored in a variable or passed to a
  generic parameter, for compressing and unpacking alike, since each now has a
  form for bytes and one for text. The signature below selects the byte overload.

  ```nim fragment
  let pack: proc(src: openArray[byte], level: range[0 .. 9]): seq[byte] {.
    nimcall, raises: []
  .} = gzip
  ```

  For text, use a wrapper such as `proc (s: string): seq[byte] = gzip(s)`.
- The table compares compressed sizes with 0.5.0.

  | Data | Level 6, the default | Levels 4, 5, 7, 8 and 9 |
  |---|---|---|
  | JSON | 0.2% larger | 0.6 to 1.8% smaller |
  | Logs | 0.1% larger | 0.3 to 0.7% smaller |
  | Plain text | 0.35% smaller | 0.35 to 0.6% smaller |
  | Base64, noisy RGBA images | about 2% smaller | about 2% smaller |
  | Drawings in flat colours | up to 7% smaller | up to 7% smaller |
  | Noisy 16-bit images, audio | about 0.5% larger | about 0.5% larger |
  | Noisy 8-bit grayscale images | up to 8% larger | up to 8% larger |

  The larger results are about the same size as zlib's. DNA with repeats
  comes out 0.75% larger at level 7, matching zlib. At levels 1 to 3, sizes
  usually stay within about 0.5%, or within 2% for drawings. Large, highly
  repetitive inputs can shrink at every level from 1 to 9. For example,
  4 MiB of zeros shrinks by 17%. A file that changes its kind of data
  midway can grow by about 3 KB for each change.
- The six writing calls, `describe` and `ok` declare `{.raises: [].}`, as
  the other reading calls did.

### Faster

- Text and JSON compress faster at levels 6 and 7.
- Adler-32 for zlib is faster, especially on larger buffers and in programs
  compiled for `x86-64-v3`. CRC-32 for gzip is faster too.
- Decoding into a growing result does less work when growth reaches the
  output limit or the decoder releases excess capacity.

## 0.5.0 (2026-12-24)

### Reading

- `adler32` is no longer available through `import nimDeflate/inflate`.
- **Breaking change.** Replace `isNoAdler` with `isNoChecksum` and `isBadAdler`
  with `isBadChecksum`. The old names have no aliases.
- `gunzip` and `gunzipInto` read gzip files, including concatenated members.
  The output limit applies to the whole file.
- `describe` words header and checksum failures for zlib and gzip alike.

### Writing

- `gzip` returns a deterministic gzip member, and `addGzip` appends a member
  directly to a string or byte sequence. Both use compression levels 0 to 9.
- Compressing small inputs takes less time.

## 0.4.0 (2026-12-24)

### Reading

- `inflate` and `inflateRaw` accept an optional `sizeHint` to reserve output space
  without changing the decode limit.
- Reading small streams takes less time.

## 0.3.0 (2026-12-23)

### Writing

- `deflate` now returns `seq[byte]`. Pass the result directly instead of through
  `toOpenArrayByte`. For a string use `addDeflate(text, src)`.
- `deflateRaw` returns a raw Deflate stream. `addDeflate` and `addDeflateRaw`
  append zlib and raw Deflate streams directly to a string or byte sequence.
- Compressing small inputs uses less memory and time.

### Reading

- Zlib streams with a complete final block and a missing or incomplete Adler-32
  return `isNoAdler` with all decoded bytes. Callers that checked `isTruncated`
  for a missing checksum should check `isNoAdler`.
- `ok` now also accepts `Inflated` results from `inflate` and `inflateRaw`.

## 0.2.0 (2026-12-23)

- Adds `deflate(src, level)` to write zlib streams with compression levels 0 to 9.
- Adds `inflate` and `inflateRaw` to decode streams of unknown size up to a byte limit.

## 0.1.0 (2026-12-23)

First release. Reads zlib and raw Deflate streams into fixed-size caller buffers
with typed statuses and byte counts.

Not yet: compression, gzip, growing output (the decoded size must be known
beforehand), streaming, and preset dictionaries.
