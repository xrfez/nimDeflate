# Changelog

## Unreleased

- Without Nim installed you can build and test in a container, with an editor that reads
  devcontainer files or with Docker alone. See `contrib/devcontainer`.

- Added task guides, a status reference, and a generated API reference.

### Reading

- Reading zlib data is faster: the Adler-32 checksum is summed in 16-byte blocks
  from 32 bytes on.
- Decoding into a growing result takes fewer instructions when the last growth
  stops at the limit or an oversized buffer is released.

### Writing

- Compare matches eight bytes at a time to speed up compression while preserving the output bytes.
- Writing zlib data is faster for the same reason: longer inputs are checksummed
  a block at a time.

### gzip

## 0.5.0 (2026-12-24)

### Reading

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
