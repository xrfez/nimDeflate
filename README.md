# nimDeflate

nimDeflate reads zlib (RFC 1950) and raw Deflate (RFC 1951) streams in pure Nim with no
external dependencies. It currently provides decompression only.

- Reads stored, fixed-Huffman, and dynamic-Huffman blocks.
- The length of the caller-provided destination sets both the expected decoded size and
  the output limit in bytes. Pass an empty buffer for a stream that decodes to zero bytes.
  The decoder uses the input slice and destination directly, with no heap allocation.
- Returns a status and byte counts. It refuses preset dictionaries, malformed blocks and
  codes, invalid match distances, truncated input, and output sizes that differ from the
  destination length. The zlib reader also checks the header and Adler-32 checksum and
  reports trailing bytes. The raw reader reports where the final block ends in `used`.

## Build

    nim test

## Example

```nim
import nimDeflate

let src = [0x78'u8, 0x9C, 0x4B, 0x04, 0x00, 0x00, 0x62, 0x00, 0x62]
var dst: array[1, byte]
let decoded = inflateInto(src, dst)
if decoded.ok():
  echo char(dst[0]) # a
else:
  echo describe(decoded.status)
```

Use `inflateRawInto` for input without the zlib wrapper. See the
[architecture and decoding contract](docs/architecture.md) for status and buffer details.
