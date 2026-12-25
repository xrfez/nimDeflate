# Decode an HTTP body as it arrives

`Body` below takes a message body chunk by chunk and decodes what `Content-Encoding` names.
Call `add` for each chunk your library hands you and `finish` at the end of the body.
The callback gets the decoded bytes, at most `cap` in all. A body with no
`Content-Encoding` is not compressed: do not pass it here.

The program runs as it is. Copy everything above the line that says checks.

```nim
import std/strutils
import nimDeflate

type Body = object
  decoder: Inflater
  cap: int64
  onData: proc(data: openArray[byte])
  orRaw: bool # `deflate`: without a zlib header it is read as raw Deflate
  first: string # what was taken before the header could be judged
  extra: bool # bytes followed the end of the stream

proc initBody(coding: string, cap: int64, onData: proc(data: openArray[byte])): Body =
  let format =
    case coding.strip.toLowerAscii
    of "gzip", "x-gzip":
      dfGzip
    of "deflate":
      dfZlib
    else:
      raise newException(ValueError, "unsupported Content-Encoding: " & coding)
  Body(
    decoder: initInflater(format, cap),
    cap: cap,
    onData: onData,
    orRaw: format == dfZlib,
  )

proc decode(b: var Body, chunk: openArray[char], final: bool): FeedResult =
  var output: array[65536, byte]
  var at = 0 # chunk[at .. ^1] is still to be decoded
  while true:
    result = b.decoder.feed(chunk.toOpenArray(at, chunk.high), output, final)
    if b.orRaw and result.status == isBadHeader:
      b.orRaw = false
      b.decoder = initInflater(dfRaw, b.cap)
      discard b.decode(b.first, final = false) # feed again what earlier calls took
    else:
      at += result.consumed
      if result.written > 0:
        b.onData(output.toOpenArray(0, result.written - 1))
      if result.state != fsNeedOutput:
        break
  if b.orRaw and b.first.len + at < 2: # too short for a zlib header
    for c in chunk.toOpenArray(0, at - 1):
      b.first.add c
  if result.state == fsDone and at < chunk.len:
    b.extra = true # only raw Deflate ends before `final`

proc add(b: var Body, chunk: openArray[char]): bool =
  ## False: the body is refused, so stop reading. `finish` says why.
  let r = b.decode(chunk, final = false)
  not b.extra and (r.state != fsDone or r.status == isOk)

proc finish(b: var Body): InflateStatus =
  ## Call this only when the whole body has arrived.
  result = b.decode("", final = true).status
  if result == isOk and b.extra:
    result = isTrailing

var got = ""
proc keep(data: openArray[byte]) =
  for x in data:
    got.add char(x)

var body = initBody("gzip", cap = 1_000_000, keep)
var wire = ""
wire.addGzip("hello, world")
for chunk in [wire[0 ..< 5], wire[5 .. ^1]]: # as your library hands them over
  if not body.add(chunk):
    break
doAssert body.finish() == isOk and got == "hello, world"

block: # checks of this page: not needed in your program
  proc run(coding, packed: string, size: int, cap = 1_000_000'i64): InflateStatus =
    got = ""
    var body = initBody(coding, cap, keep)
    var at = 0
    while at < packed.len and body.add(packed[at ..< min(at + size, packed.len)]):
      at += size
    body.finish()

  let text = "one line of a response\n".repeat(5000)
  var gz, zl, raw = ""
  gz.addGzip(text)
  zl.addDeflate(text)
  raw.addDeflateRaw(text)
  for (coding, packed) in {"X-GZip": gz, "deflate": zl, "deflate": raw}:
    for size in [1, 3, 777]:
      doAssert run(coding, packed, size) == isOk and got == text
    doAssert run(coding, packed, 777, cap = 1000) == isTooLong and got.len == 1000
    doAssert run(coding, packed[0 ..< packed.len div 2], 777) == isTruncated
  doAssert run("deflate", raw & "x", 3) == isTrailing
  doAssertRaises(ValueError):
    discard initBody("br", 1000, keep)
```

## Why it is read this way

The header decides the format; nimDeflate has no call that guesses it from the bytes.
`deflate` means a zlib stream
([RFC 9110, 8.4.1.2](https://www.rfc-editor.org/rfc/rfc9110#section-8.4.1.2)), and the RFC
notes that some senders leave out the zlib wrapper. A raw stream has no checksum, so damage
that still decodes ends in `isOk`.

Raw Deflate can by chance begin like a zlib header: its first block must be a stored one, not
the last, with non-zero unused bits, which zlib does not write. Such a body is read as zlib,
is not tried again, and fails.

## Around the decoder

The end of a body comes from its length or its last chunk. Do not call `finish` when the
connection drops first: see [Say when the input ends](large-files.md#say-when-the-input-ends).
What `onData` gets is
[unverified until the end](large-files.md#output-is-unverified-until-the-end), and `cap` does
not bound [the compressed bytes](uploads.md#what-the-cap-covers). [Limits and errors](../limits.md)
explains each status.

A whole gzip body that is small needs none of this: `gunzip(body, limit = n)`. To compress a
response, see [Compress bytes or text](compress.md).
