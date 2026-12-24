# Changelog

## Unreleased

- Without Nim installed you can build and test in a container, with an editor that reads
  devcontainer files or with Docker alone. See `contrib/devcontainer`. In the container
  git accepts a repository that belongs to another user, which is how one on a Windows
  drive looks from inside.

- Added task guides, a status reference, and a generated API reference.

### Text

- Every call takes text as well as bytes: a `string`, a slice of one, or an array or `seq`
  of `char`. `gzip("hello")` and `gunzip(readFile("a.gz"), limit = n)` compile.
- `toString` gives the decoded bytes of a result as a `string`.
- The six writing calls declare `{.raises: [].}`, as the reading calls do.
- A call kept in a variable now needs its type spelled out. `let pack = gzip` no longer
  compiles, since every call has two forms, and the type selects the one for bytes:

  ```nim fragment
  let pack: proc(src: openArray[byte], level: range[0 .. 9]): seq[byte] {.
    nimcall, raises: []
  .} = gzip
  ```

### Reading

- Unpack a file or stream larger than memory: `initInflater` and `feed` decode raw
  Deflate, zlib and gzip a buffer at a time, under an output limit. A caller works
  with the types `Inflater`, `FeedResult` and `FeedState`. `status` is never `isOk`
  before the end. `ok` tells a finished, verified stream. `DeflateFormat` names the
  format. See `docs/guide/large-files.md`.
- Decoding in pieces takes fewer instructions for matches the fast loop leaves
  to the careful loop, especially with small buffers.
- Speed up zlib reads and writes on larger buffers with a faster Adler-32 checksum,
  including in programs compiled for `x86-64-v3`.
- Decoding into a growing result takes fewer instructions when the last growth
  stops at the limit or an oversized buffer is released.

### Writing

- `addDeflate`, `addDeflateRaw` and `addGzip` accept their target, or a slice of it, as
  the source, as in `addGzip(s, s)`. Until now that could read freed memory.
- Compare matches eight bytes at a time to speed up compression while preserving the output bytes.
- Text and JSON compress faster at levels 6 and 7 with a shorter second match search.
- Sizes from `deflate`, `deflateRaw`, `gzip`, `addDeflate`, `addDeflateRaw` and
  `addGzip` changed, and the compressed bytes differ from 0.5.0. At levels 4 to 9
  a three-byte match is taken only within 4,096 bytes, as in zlib.
  - JSON sizes stay within 0.2% of 0.5.0 at level 6 and are 0.6% smaller at
    level 7, 0.8% at level 4, 1.3% at level 5, and 1.6 to 1.8% at levels 8
    and 9. Base64 and noisy RGBA images come out about 2% smaller. Plain text
    is about half a percent smaller. Logs stay within half a percent at
    levels 6 and 7. Drawings in flat colours come out up to 7% smaller.
  - Noisy 8-bit grayscale images come out up to 8% larger, noisy 16-bit
    images and audio about half a percent, at the size zlib gives.
  - At levels 1 to 3, sizes stay within about half a percent of 0.5.0's, and
    drawings in flat colours within 2%. Large inputs that are almost entirely
    repetition are excepted, not only zeros.
  - 4 MiB of zeros comes out 17% smaller, and 4 MiB of one repeated RGBA pixel
    18% smaller, at levels 1 to 9. Other such inputs also come out smaller.
  - A file that changes its kind of data midway can come out about 3 KB larger
    for each change.

### gzip

- Process CRC-32 in 16-byte blocks to speed up gzip reads and writes.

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
