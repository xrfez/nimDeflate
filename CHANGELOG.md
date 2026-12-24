# Changelog

## Unreleased

### Reading

- `initInflater` and `feed` decode raw Deflate, zlib and gzip a buffer at a time under
  an output limit, so a file or stream can be larger than memory. Choose a `DeflateFormat`
  and use the `FeedState` in each `FeedResult` to decide what to do next. `status` is
  never `isOk` before the end, and `ok` reports a finished, verified stream. See
  [decode in pieces](docs/guide/large-files.md).
  `feed` takes fewer instructions on compressed text, especially with small buffers.
  Decoding into a growing result takes fewer instructions when the last growth stops
  at the limit or an oversized buffer is released.

### Writing

- `addDeflate`, `addDeflateRaw` and `addGzip` accept their target or a slice of it as
  the source, as in `addGzip(s, s)`. The input is copied before the target grows.
- Compression compares matches eight bytes at a time to speed up the search.
  Levels 6 and 7 trade a little size for speed on some inputs by shortening the
  second match search, which speeds up text and JSON compression.
- Compressed bytes differ from 0.5.0. At levels 4 to 9 a three-byte match is taken
  only within 4,096 bytes, as in zlib.
  Across three seeds, JSON is 0.8% smaller at level 4, 1.3% smaller at 5, 0.2%
  larger at 6 (the default), 0.6% smaller at 7, and 1.6% to 1.8% smaller at 8 and 9.
  Plain text is about 0.35% smaller at levels 6 and 7 and about 0.5% smaller
  at 4, 5, 8 and 9. Logs are 0.4% smaller at level 4, 0.3% smaller at 5, 0.1%
  larger at 6, 0.3% smaller at 7, and 0.7% smaller at 8 and 9. DNA with repeats is
  0.75% larger at level 7, matching zlib. Noisy 8-bit grayscale images are up to
  8% larger, and noisy 16-bit images and audio about 0.5% larger, also at zlib's
  size. Base64 and noisy RGBA images are about 2% smaller, and drawings in flat
  colours are up to 7% smaller.
- At levels 1 to 3, sizes usually stay within about 0.5% of 0.5.0, and within 2%
  for drawings in flat colours. Large, highly repetitive inputs can shrink much more.
  At levels 1 to 9, 4 MiB of zeros shrinks by 17% and 4 MiB of a repeated RGBA pixel
  by 18%. A file that changes its kind of data can grow by about 3 KB for each change.
- A faster Adler-32 speeds up zlib reads and writes on larger buffers, including
  in programs compiled for `x86-64-v3`. Processing CRC-32 in 16-byte blocks speeds
  up gzip reads and writes.

### Text

- Every call that takes bytes also accepts a `string`, a slice of one, or an array
  or `seq` of `char`. `gzip("hello")` and `gunzip(readFile("a.gz"), limit = n)`
  compile. `toString` gives the decoded bytes of a result as a `string`. The six
  writing calls declare `{.raises: [].}`, as the reading calls do.
- With two forms of `gzip`, `let pack = gzip` is ambiguous. An explicit proc type
  selects the byte form.
  `let pack: proc(src: openArray[byte], level: range[0 .. 9]): seq[byte] {.nimcall, raises: [].} = gzip`.
  For text, wrap the call in a proc such as `proc (s: string): seq[byte] = gzip(s)`.

### Guides and builds

Added task guides, a status reference, and a generated API reference. Build and test
without installing Nim using Docker or an editor that reads devcontainer files. See
`contrib/devcontainer`. Git inside the container accepts repositories owned by another
user, including those mounted from a Windows drive.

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
