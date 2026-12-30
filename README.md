# nimDeflate

Deflate, zlib and gzip in plain Nim for input you cannot trust: as strict as zlib, never more
output than the limit you give, whole or in pieces, and a status instead of an exception.

```nim
import nimDeflate

proc receive(upload: openArray[byte]) =
  let r = gunzip(upload, limit = 1000) # never gives more than 1000 bytes
  if r.ok:
    echo r.toString
  else: # r.data holds what came out before the fault: do not trust it
    echo "refused: ", r.status, " after ", r.data.len, " bytes"

let good = gzip("hello")
receive(good) # hello
receive(good[0 .. ^5]) # refused: isNoChecksum after 5 bytes
receive(gzip(newString(1_000_000))) # refused: isTooLong after 1000 bytes
```

## Why this one

The commands run in a checkout of this repository.

- **The same verdict as C zlib** on 2392 inputs, 2214 of them changed or cut on purpose: 523
  accepted, 1869 refused. Counted with zlib 1.2.13; the last line of `nim c -r tests/tzlib.nim`
  (Python 3.8 or newer) gives the numbers for yours.
- **Bounded.** Every decode has a limit: a number you give, or the size of your buffer. Decoding
  into your buffer or with `feed` allocates no heap memory (`nim c -r tests/tnoalloc.nim`).
- **No call raises**, [whatever the stream holds](docs/stability.md#from-10).
- **Text speed.** Unpacking 2 MiB of text takes about two thirds of C zlib 1.3's time.
  At level 1, compressing that text takes 0.83 to 0.85 times zlib's time on the two processors
  measured. [Speed measurements](bench/README.md#speed-measured).
- **Sizes like zlib's**: at most 0.5% larger on 222 of 232 pairs of data and level, with zlib
  1.2.13 (`nim bench -- --sizes`). The other ten, up to 3.84% larger, are
  [named](bench/README.md#compression-sizes-by-input-kind).
- **Tested on** Linux, Windows, macOS, 32-bit Linux, Nim 2.2.0 and Nim devel, by
  [CI](.github/workflows/ci.yml) on pushes to `main` and `devel`; a failure on Nim devel does not
  stop it. By hand, on 64-bit Linux: 4.5 GiB in one stream (`nim big`).
- **Nothing to ship with it**: no C library, no DLL, no other package.

## What it is not

- Not for archives: [zippy](https://github.com/guzba/zippy) has zip and tar.
- Not the fastest: if speed comes first, try [qippy](https://github.com/qouver/qippy) on your own
  data. It unpacks 2 MiB of text in about half to two thirds of nimDeflate's time. At levels 6 and
  9, zippy and qippy compress that text in about a third of nimDeflate's time, to sizes within
  0.3% of ours; nimDeflate takes 1.2 to 1.4 times C zlib's time.
  [Speed measurements](bench/README.md#speed-measured).
- Not several threads for one .gz file: [gzfast](https://github.com/telatin/gzfast) does that.
- It does not guess the format: you call `gunzip`, `inflate` (zlib) or `inflateRaw`. It has no
  preset dictionaries.

## Install

Requires Nim 2.2.0 or newer.

    nimble install https://github.com/xrfez/nimDeflate

In a project's nimble file:

    requires "https://github.com/xrfez/nimDeflate >= 0.7.1"

Before 1.0 a new version [may change calls](docs/stability.md); the [changelog](CHANGELOG.md)
says how.

## I want to ...

| Job | Page |
|---|---|
| take a gzip upload from strangers, with a cap | [Unpack an upload under a cap](docs/guide/uploads.md) |
| decode an HTTP body, whole or in chunks | [Decode an HTTP body](docs/guide/http.md) |
| send a compressed reply | [Answer with a compressed body](docs/guide/http-response.md) |
| read a .gz file line by line | [Read a .gz file line by line](docs/guide/gz-lines.md) |
| unpack a file larger than memory | [Unpack a large file](docs/guide/large-files.md) |
| compress a file larger than memory | [Compress a large file](docs/guide/compress-large.md) |
| compress WebSocket messages | [Compress WebSocket messages](docs/guide/websocket.md) |
| write a PNG file, or a stream in a PDF | [Write a PNG file or a PDF stream](docs/guide/png.md) |
| move a program from zippy or qippy | [Move from zippy or qippy](docs/guide/from-zippy.md) |

Everything else, with the API and the meaning of each status: [documentation index](docs/index.md).

## Running the tests

In a checkout: `nim test`. Without Nim on your machine,
[contrib/devcontainer](contrib/devcontainer/README.md) is a small container that has what is
needed, for your editor or for Docker alone.
