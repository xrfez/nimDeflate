# nimDeflate

nimDeflate compresses and decompresses zlib, raw Deflate, and gzip streams,
whole or a buffer at a time, in pure Nim, with no external dependencies.

- Decode untrusted input with a size bound you set. Every decode returns a
  status and reports how much input it consumed and output it produced.
  Decoding never raises.
- A gzip file with several members decodes into one output, with a checksum
  and length check for each member.
- Decode into a buffer you already have or let the library grow a byte
  sequence up to your limit.
- [Compress](docs/guide/compress-large.md) or [unpack](docs/guide/large-files.md) a file
  larger than memory through two small buffers.
- Give any call a `string` or bytes, and have a result as text with `toString`.
- ZIP and tar archives require other libraries.

## Install

Requires Nim 2.2.0 or newer.

    nimble install https://github.com/xrfez/nimDeflate

In a project's nimble file:

    requires "https://github.com/xrfez/nimDeflate >= 0.7.0"

## Compress and read back

```nim
import nimDeflate

let packed = deflate("hi")
let decoded = inflate(packed, limit = 100)
if decoded.ok:
  echo decoded.toString # hi
else:
  echo describe(decoded.status)

doAssert decoded.ok and decoded.toString == "hi", "zlib round trip"
```

## Documentation

The [documentation index](docs/index.md) leads to the guides, the full API,
and the decoder's limits and error statuses.

## Running the tests

Needs a checkout of the repository.

    nim test

Each test task builds the tester in a private folder and reuses the finished executable
when its inputs match. Concurrent runs can use the same finished tester.

Without Nim on your machine: [contrib/devcontainer](contrib/devcontainer/README.md) is a
small container that has what is needed, for your editor or for Docker alone.
