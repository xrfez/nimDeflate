# nimDeflate

nimDeflate reads and writes zlib (RFC 1950), raw Deflate (RFC 1951), and gzip
(RFC 1952) streams. It uses pure Nim with no external dependencies.

- Reading is for untrusted input. It never writes past the destination and never
  raises. Every failure is a status.
- Writes zlib, raw Deflate, and gzip with compression levels 0 to 9 (default 6).
  Level 0 stores the input verbatim inside the stream.
- Writes deterministic gzip members with a fixed header and no filename or timestamp.
- Reads stored, fixed-Huffman, and dynamic-Huffman blocks.
- Reads all members of a gzip file into one output. Each member has its own CRC-32
  and length check. Only zero padding is accepted after the last member.
- For a known decoded size, `inflateInto`, `inflateRawInto` and `gunzipInto` fill a buffer
  of that exact size without heap allocation. Pass an empty buffer for a stream that decodes to
  zero bytes.
- For an unknown size, `inflate`, `inflateRaw` and `gunzip` grow a byte sequence up to
  a limit you choose. Even on failure you get the bytes decoded so far.
  An optional `sizeHint` estimates the decoded byte count without changing the limit.
- Returns a status and byte counts. It refuses preset dictionaries, malformed blocks and
  codes, invalid match distances, truncated input, and output that passes the limit or
  differs from the buffer's size. The zlib reader also checks the header and Adler-32
  checksum and reports trailing bytes. The raw reader reports where the final block ends
  in `used`.
- Checksum failures have their own statuses. When the data is complete, `isNoChecksum` means
  the checksum or gzip trailer is missing or incomplete. `isBadChecksum` means the
  checksum or gzip length is wrong. `isTruncated` means the header or data ends too soon.

## Not yet

Writing is missing streaming and preset dictionaries.
Reading is missing streaming and preset dictionaries.

## Install

Requires Nim 2.4.2 or newer.

    nimble install https://github.com/xrfez/nimDeflate

In a project's nimble file:

    requires "https://github.com/xrfez/nimDeflate >= 0.5.0"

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

## Write and read gzip

```nim
import nimDeflate

let data = [byte('h'), byte('i')]
let packed = gzip(data)
let decoded = gunzip(packed, limit = 100)
if decoded.ok:
  echo char(decoded.data[0]), char(decoded.data[1]) # hi
else:
  echo describe(decoded.status)
```

Use `addGzip(dst, src)` to append a gzip member to a string or byte sequence.
The source and destination must use separate storage.

The limit and optional `sizeHint` count bytes across all members. If a later member
fails, `data` still holds the earlier output and the bytes decoded before the error.

See the
[architecture and decoding contract](docs/architecture.md) for status and buffer details.

## Running the tests

Needs a checkout of the repository.

    nim test

Without Nim on your machine: [contrib/devcontainer](contrib/devcontainer/README.md) is a
small container that has what is needed, for your editor or for Docker alone.
