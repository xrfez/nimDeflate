# Changelog

## Unreleased

- Without Nim installed you can build and test in a container, with an editor that reads
  devcontainer files or with Docker alone. See `contrib/devcontainer`. In the container
  git accepts a repository that belongs to another user, which is how one on a Windows
  drive looks from inside.

- Added task guides, a status reference, and a generated API reference.

### Reading

- Unpack a file or stream larger than memory: `initInflater` and `feed` decode raw
  Deflate, zlib and gzip a buffer at a time, under an output limit, and `ok` tells a
  finished, verified stream. See `docs/guide/large-files.md`.
- Speed up zlib reads and writes on larger buffers with a faster Adler-32 checksum,
  including in programs compiled for `x86-64-v3`.
- Decoding into a growing result takes fewer instructions when the last growth
  stops at the limit or an oversized buffer is released.

### Writing

- Compare matches eight bytes at a time to speed up compression while preserving the output bytes.
- JSON, base64, hexadecimal text and noisy images come out a few percent smaller at
  levels 4 to 9, most other data a little. The compressed bytes differ from 0.5.0.
  A file that changes its kind of data midway can come out up to 2 KB larger than before.

### gzip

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
