# nimDeflate

nimDeflate compresses and decompresses zlib, raw Deflate, and gzip streams
in pure Nim, with no external dependencies.

- Decode untrusted input with a size bound you set. Every decode returns a
  status and reports how much input it consumed and output it produced.
  Decoding never raises.
- A gzip file with several members decodes into one output, with a checksum
  and length check for each member.
- Decode into a buffer you already have or let the library grow a byte
  sequence up to your limit.
- Unpack a file larger than memory by [decoding it in pieces](docs/guide/large-files.md).
- ZIP archives, tar archives, and compressing in pieces require other libraries.

## Install

Requires Nim 2.4.2 or newer.

    nimble install https://github.com/xrfez/nimDeflate

In a project's nimble file:

    requires "https://github.com/xrfez/nimDeflate >= 0.5.0"

## Compress and read back

At compression levels 1 through 9, the worst-case block overhead is five bytes
per 16,383 input bytes, rounded up to at least one block. Level 0 stores up to
65,535 bytes per block. The zlib and gzip wrappers add their own bytes.

```nim
import nimDeflate

let data = [byte('h'), byte('i')]
let packed = deflate(data)
let decoded = inflate(packed, limit = 100)
if decoded.ok:
  echo char(decoded.data[0]), char(decoded.data[1]) # hi
else:
  echo describe(decoded.status)

doAssert decoded.ok and decoded.data == @[byte('h'), byte('i')], "zlib round trip"
```

## Documentation

The [documentation index](docs/index.md) leads to the guides, the full API,
and the decoder's limits and error statuses.

## Running the tests

Needs a checkout of the repository.

    nim test

Without Nim on your machine: [contrib/devcontainer](contrib/devcontainer/README.md) is a
small container that has what is needed, for your editor or for Docker alone.
