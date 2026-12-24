# nimDeflate

nimDeflate reads and writes zlib (RFC 1950) and raw Deflate (RFC 1951) streams in
pure Nim with no external dependencies.

- Reading is for untrusted input. It never writes past the destination and never
  raises. Every failure is a status.
- Writes zlib and raw Deflate streams with compression levels 0 to 9 (default 6).
  Level 0 stores the input verbatim inside the stream.
- Reads stored, fixed-Huffman, and dynamic-Huffman blocks.
- For a known decoded size, `inflateInto` and `inflateRawInto` fill a buffer of that
  exact size without heap allocation. Pass an empty buffer for a stream that decodes to
  zero bytes.
- For an unknown size, `inflate` and `inflateRaw` grow a byte sequence up to a limit
  you choose. Even on failure you get the bytes decoded so far.
  An optional `sizeHint` estimates the decoded byte count without changing the limit.
- Returns a status and byte counts. It refuses preset dictionaries, malformed blocks and
  codes, invalid match distances, truncated input, and output that passes the limit or
  differs from the buffer's size. The zlib reader also checks the header and Adler-32
  checksum and reports trailing bytes. The raw reader reports where the final block ends
  in `used`.
- Checksum failures have their own statuses. When the data is complete, `isNoChecksum` means
  the checksum is missing or incomplete, and `isBadChecksum` that it is wrong. `isTruncated`
  means the header or the data ends too soon.

## Not yet

Writing is missing gzip, streaming, and preset dictionaries.
Reading is missing gzip, streaming, and preset dictionaries.

## Install

Requires Nim 2.4.2 or newer.

    nimble install https://github.com/xrfez/nimDeflate

In a project's nimble file:

    requires "https://github.com/xrfez/nimDeflate >= 0.4.0"

## Compress and read back

```nim
import nimDeflate

let data = [byte('h'), byte('i')]
let packed = deflate(data)
let decoded = inflate(packed, limit = 100)
if decoded.ok:
  echo char(decoded.data[0]), char(decoded.data[1]) # hi
else:
  echo describe(decoded.status)
```

Use `addDeflate(dst, src)` to append a zlib stream directly to a string or byte sequence.
`src` must not be a view into `dst`.
Use `deflateRaw` or `addDeflateRaw` to write raw Deflate.

## Read into a buffer

```nim
import nimDeflate

let src = [0x78'u8, 0x9C, 0x4B, 0x04, 0x00, 0x00, 0x62, 0x00, 0x62]
var dst: array[1, byte]
let decoded = inflateInto(src, dst)
if decoded.ok:
  echo char(dst[0]) # a
else:
  echo describe(decoded.status)
```

Use `inflateRaw` or `inflateRawInto` for input without the zlib wrapper.

See the
[architecture and decoding contract](docs/architecture.md) for status and buffer details.

## Running the tests

Needs a checkout of the repository.

    nim test
