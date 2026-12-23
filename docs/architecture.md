# nimDeflate architecture

## Modules

- `src/nimDeflate.nim` re-exports the decoding API and the `deflate` proc.
- `src/nimDeflate/inflate.nim` decodes raw Deflate and validates the zlib wrapper.
- `src/nimDeflate/deflate.nim` builds blocks from bytes and writes the zlib wrapper.
- `src/nimDeflate/huffman.nim` builds the encoder's Huffman codes and writes bits.
- `tests/utils/deflatewrite.nim` writes fixtures. `tests/utils/inflateref.nim` is the
  byte-at-a-time reference used to compare status, counts, and destination bytes.
- `tests/fuzz/finflate.nim` is the libFuzzer target. It and `tests/tfuzzinflate.nim` share
  `tests/utils/inflateprobe.nim`, which runs the reader against the reference.

## Layers and import rules

The reader depends only on the Nim standard library. The raw decoder reads stored, fixed,
and dynamic blocks into the supplied destination. The zlib entry point checks the wrapper
header, delegates to the raw decoder, and validates Adler-32 and the end of the stream.

Huffman blocks have two loops. A fast one, without bounds checks, runs while at least 8
input bytes and 258 bytes of output room remain. A checked one decodes everything else and
decides every failure.

The encoder imports `huffman` and the Adler-32 helper from `inflate`. Both encoder
modules use only the standard library beyond those imports. The public facade
exports the compressor entry point and keeps the encoding helpers internal.

Level 0 emits stored blocks. At levels 1 through 9, the encoder compares the bit
cost of storing the bytes (including alignment), using fixed Huffman codes, and
using Huffman codes fitted to the block (including their header). Ties favor
stored blocks, then fixed codes.

## Threads and data ownership

Each call runs synchronously and keeps its decoding state local. Callers provide the
compressed bytes and a separate writable destination of the exact expected size. Both
buffers remain caller-owned. The decoder checks available output space before writing.

The encoder returns a new string with the entire zlib stream. While compressing,
it keeps two 32,768-entry position tables for its 32 KiB search window and buffers
tokens for at most one block of 65,535 input bytes. The history carries over
between blocks.

## Decoding contract

`InflateResult.status` identifies the outcome. `written` is the number of output bytes
written, and `used` is the number of input bytes consumed. On a failure, only `isTooShort`
and `isTrailing` report a completed decode. Other failures can leave partial or
unverified bytes in the destination.

For raw Deflate, `used` marks the byte boundary after the final block, so callers can
locate data that follows it. For zlib, `isTrailing` means the exact expected size was
written and the checksum matched. A shorter zlib stream with a valid checksum returns
`isTooShort` even when bytes follow it.
