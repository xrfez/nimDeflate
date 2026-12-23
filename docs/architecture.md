# nimDeflate architecture

## Modules

- `src/nimDeflate.nim` re-exports the reader's public API.
- `src/nimDeflate/inflate.nim` decodes raw Deflate and validates the zlib wrapper.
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

## Threads and data ownership

Each call runs synchronously and keeps its decoding state local. Callers provide the
compressed bytes and a separate writable destination of the exact expected size. Both
buffers remain caller-owned. The decoder checks available output space before writing.

## Decoding contract

`InflateResult.status` identifies the outcome. `written` is the number of output bytes
written, and `used` is the number of input bytes consumed. On a failure, only `isTooShort`
and `isTrailing` report a completed decode. Other failures can leave partial or
unverified bytes in the destination.

For raw Deflate, `used` marks the byte boundary after the final block, so callers can
locate data that follows it. For zlib, `isTrailing` means the exact expected size was
written and the checksum matched. A shorter zlib stream with a valid checksum returns
`isTooShort` even when bytes follow it.
