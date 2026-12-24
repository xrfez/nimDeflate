# nimDeflate architecture

## Modules

- `src/nimDeflate.nim` re-exports the decoding and encoding APIs.
- `src/nimDeflate/inflate.nim` decodes raw Deflate blocks and validates the zlib
  wrapper.
- `src/nimDeflate/pieceblocks.nim` resumes raw Deflate blocks with caller-owned buffers and a 32 KiB history ring.
- `src/nimDeflate/private/inflatekernel.nim` provides the bit reader, Huffman symbol
  decoder and fast loop used by `inflate` and `pieceblocks`.
- `src/nimDeflate/hufftables.nim` builds the decoder's Huffman tables, including
  the fixed tables at compile time.
- `src/nimDeflate/adler32.nim` computes the Adler-32 checksum for both zlib wrappers.
- `src/nimDeflate/gunzip.nim` reads gzip members using `inflate` and `crc32`.
- `src/nimDeflate/crc32.nim` computes CRC-32 eight bytes at a time using eight
  tables built at compile time.
- `src/nimDeflate/deflate.nim` writes raw Deflate blocks and adds the wrappers
  for zlib streams and gzip members.
- `src/nimDeflate/huffman.nim` builds the encoder's Huffman codes and writes bits.
- `tests/utils/deflatewrite.nim` writes fixtures. `tests/utils/inflateref.nim` is the
  byte-at-a-time reference used to compare status, counts, and destination bytes.
- `tests/fuzz/finflate.nim` is the decoder's libFuzzer target. It and
  `tests/tfuzzinflate.nim` share `tests/utils/inflateprobe.nim`, which runs the reader
  against the reference.
- `tests/fuzz/fdeflate.nim` is the compressor's libFuzzer target. It and
  `tests/tfuzzdeflate.nim` share `tests/utils/deflateprobe.nim`, which reads back what
  the zlib and raw Deflate writers wrote.

## Layers and import rules

`inflate` imports `hufftables`, `adler32` and `private/inflatekernel`. The kernel also
imports `hufftables`. `pieceblocks` imports `hufftables`, `inflate` (for the status) and
the kernel. The raw decoder reads stored, fixed and dynamic blocks. Both
zlib entry points check the wrapper header, delegate to the raw decoder, and
validate Adler-32 and the end of the stream.

`decodeBlocks` starts a fresh match history at the supplied output offset and
leaves spare space in the destination. The raw wrapper trims a growing sequence
or checks that the fixed buffer is full.

Huffman blocks have two loops. A fast one, without bounds checks, runs while at least 8
input bytes and 258 bytes of output room remain. A checked one decodes everything else and
decides every failure.

Both loops look a code up in a first-level table indexed with as many bits as the longest
code of its set has, at most 10. Only those entries are filled, and longer codes are
decoded bit by bit in the checked loop.

`gunzip` imports `inflate` and `crc32`. `deflate` imports `huffman`, `adler32` and
`crc32`. The library otherwise depends only on the Nim standard library. The public
facade imports `inflate`, `gunzip` and `deflate` and keeps the checksum and Huffman
helpers internal.

Level 0 emits stored blocks. At levels 1 through 9, the encoder compares the bit
cost of storing the bytes (including alignment), using fixed Huffman codes, and
using Huffman codes fitted to the block (including their header). Ties favor
stored blocks, then fixed codes.

## Threads and data ownership

Each call runs synchronously and keeps its decoding state local. The caller owns
the compressed bytes. The decoder specializes the block readers at compile time
for two destinations.

- `inflateInto`, `inflateRawInto` and `gunzipInto` write to a separate caller-owned buffer of the
  exact expected size. They allocate no heap memory.
- `inflate`, `inflateRaw` and `gunzip` return an `Inflated` object that owns its `data` sequence.
  Set `limit` to the maximum number of decoded bytes you can accept. Negative
  limits count as zero. An empty stream can succeed at zero. With the default
  `sizeHint = 0` or a negative hint, allocation waits for the first output byte.

A positive `sizeHint` reserves `min(sizeHint, max(0, limit), src.len * 1032)` bytes
up front.
Deflate can produce at most 258 bytes from a two-bit length and distance pair,
or 1032 bytes per input byte. The decoder checks the bound by division before
multiplying. An exact hint avoids growth and copying. An underestimate grows
normally. The hint never changes the status, decoded bytes or input consumed.

Only the checked loop grows the sequence for literals and matches. Stored blocks
reserve space only for bytes present in the input and within the limit. Growth
normally doubles the space, or makes room for the current write if it needs more.
A literal that finds no room left asks for 128 bytes; the limit and the input's bound may allow less.
The last growth uses an exact allocation if doubling would exceed either bound.
If capacity exceeds twice the decoded length, the decoder copies just the decoded
bytes into a new sequence, even on failure. During growth or this final copy,
the old and new allocations can coexist.
The fast loop borrows the buffer only while its size stays fixed.

`deflate`, `deflateRaw`, and `gzip` return byte sequences. `addDeflate`,
`addDeflateRaw`, and `addGzip` append directly to a caller's string or byte sequence.
The source and destination must use separate storage. The same block writer
serves all six calls. It tracks pending bits independently of the destination
length and pads the final block to a byte boundary.

The zlib encoder writes a two-byte header and a four-byte Adler-32 checksum.
Each gzip call writes one member. A fixed 10-byte header records Deflate, zero
flags, a zero timestamp and extra flags, and OS 255 (unknown). The trailer stores
the CRC-32 and the input length modulo 2^32 as two little-endian 32-bit integers.
Calling `addGzip` again on the same destination appends another member.

Levels 1 through 9 keep 32,768 hash buckets and a ring of back links across blocks.
The ring rounds the input length up to a power of two, with at least one and at
most 32,768 entries. Both tables store one-based positions in 32 bits for inputs
below 2 GiB and in 64 bits for larger inputs. The encoder buffers tokens for at
most one block of 65,535 input bytes. Level 0 skips both tables and the token buffer.

## Decoding contract

Both forms report an `InflateStatus` in `status` and the input byte count in `used`.
`InflateResult.written` counts bytes placed in a fixed buffer. `Inflated.data.len`
counts the returned bytes, including partial output on failure.
`ok` returns true for either result type when its status is `isOk`.

- `isOk` means the stream is complete. A fixed buffer must also be exactly full.
  Only a fixed buffer can give `isTooShort`.
- `isTooLong` means the output would exceed the bound. A growing destination
  returns the entire prefix up to the limit, even within an overlapping match
  or a stored block. A fixed destination leaves the whole offending match or
  stored block unwritten.
- `isTruncated` means the input ended inside a zlib or gzip header or
  before the end of the final Deflate block. A growing destination keeps
  available stored bytes. If they exactly reach the limit and the block is
  incomplete, the result is still `isTruncated`. A fixed destination checks
  room for the declared block first.
- Malformed headers, blocks, codes, tables and distances have distinct statuses.
  Bytes returned before an error can be incomplete or unverified.
- For raw Deflate, `used` marks the byte boundary after the final block. Following
  bytes are ignored.
- For zlib, `isNoChecksum` means the final block ended with fewer than four bytes
  of Adler-32. `isBadChecksum` means the checksum differs from the output's. Both
  statuses leave all decoded bytes unverified and `used` at the byte boundary
  after the final block. This also applies when the output is shorter than the
  fixed buffer. `written` gives its length.
- For zlib, `isTrailing` means bytes follow a complete stream with a valid checksum.
  `used` includes the checksum and excludes the extra bytes. A short fixed-buffer
  result with a valid checksum stays `isTooShort` even when bytes follow it.

## Gzip members

A file contains one or more members. Empty input gives `isTruncated`. An empty
member is valid even at the output limit. Both forms count the combined output
for the limit or buffer size, and `sizeHint` estimates that same total. Each call
to `decodeBlocks` starts at the previous output length. Neither Huffman loop
can copy from an earlier member. The growing form trims the buffer only once.

- A bad magic byte, method other than 8, reserved flag or wrong header CRC gives
  `isBadHeader`, even if later bytes are missing. The decoder skips the extra
  field, name and comment, and checks the low 16 bits of CRC-32 when present.
  A bad or cut header leaves `used` at the start of the member.
- A trailer shorter than eight bytes gives `isNoChecksum`. A mismatch in the
  member CRC-32 or its uncompressed size modulo 2^32 gives `isBadChecksum`.
  Both leave `used` at the end of the blocks. On any failure the output
  includes earlier members and the decoded prefix of the failing member.
- After a member, `1f 8b` or a lone final `1f` begins the next header. A suffix
  of zero bytes counts as padding and is included in `used`. Any other suffix,
  even zeros followed by another member, gives `isTrailing` with `used` before
  the suffix. A short fixed buffer result takes precedence as `isTooShort`.
