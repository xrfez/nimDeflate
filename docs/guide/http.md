# Decode an HTTP body

## When the whole body is in memory

Pass the value of `Content-Encoding`, or `""` if the header is missing. The cap counts output bytes,
including when the body is plain. Do not call `decodeBody` for a reply that has no body
(HEAD, 204, 304). `deflate` means zlib, but some senders leave out the zlib wrapper.
[RFC 9110, section 8.4.1](https://www.rfc-editor.org/rfc/rfc9110#section-8.4.1)

```nim
import std/[assertions, strutils]
import nimDeflate

proc decodeBody(contentEncoding, body: string, cap: Natural): string =
  let coding = contentEncoding.strip.toLowerAscii
  if coding in ["", "identity"]:
    if body.len > cap:
      raise newException(ValueError, "HTTP body exceeds the output cap")
    result = body
  else:
    let decoded =
      case coding
      of "gzip", "x-gzip":
        gunzip(body, limit = cap)
      of "deflate":
        let wrapped = inflate(body, limit = cap)
        if wrapped.status == isBadHeader:
          inflateRaw(body, limit = cap)
        else:
          wrapped
      else:
        raise
          newException(ValueError, "unsupported Content-Encoding: " & contentEncoding)
    if not decoded.ok or decoded.used != body.len:
      let status = if decoded.ok: isTrailing else: decoded.status
      raise newException(
        ValueError, "cannot decode " & coding & " body: " & status.describe
      )
    result = decoded.toString

# Without the raw retry, the raw Deflate round trip below fails.
const message = "hello, world"
var gz, zl, raw = ""
gz.addGzip(message)
zl.addDeflate(message)
raw.addDeflateRaw(message)
for (coding, wire) in {
  "": message,
  " identity ": message,
  "gzip": gz,
  " X-GZip ": gz,
  "deflate": zl,
  "deflate": raw,
}:
  doAssert decodeBody(coding, wire, message.len) == message
  doAssertRaises(ValueError):
    discard decodeBody(coding, wire, message.len - 1)
doAssertRaises(ValueError):
  discard decodeBody("deflate", raw & "x", 100)
try:
  discard decodeBody("br", message, 100)
  doAssert false, "unsupported coding was accepted"
except ValueError as error:
  doAssert error.msg == "unsupported Content-Encoding: br"
```

## When the body arrives in chunks

For chunks, use `Body` below: `add` each one, then `finish`. The callback gets at most `cap` bytes.
`Content-Encoding: identity` means not compressed, like a missing header: pass neither here.
Any coding but `gzip`, `x-gzip` and `deflate`, or a list such as `gzip, gzip`, raises `ValueError`.

The program runs as it is. Copy what stands above the line `# Your part`. Below it are a callback
and a loop to write your own way, then checks of this page.

```nim
import std/strutils
import nimDeflate

type Body = object
  decoder: Inflater
  cap: int64
  onData: proc(data: openArray[byte])
  orRaw: bool # `deflate`: without a zlib header it is read as raw Deflate
  first: string # what was taken before the header could be judged
  extra: bool # bytes were left when the decoder was done

proc initBody(coding: string, cap: int64, onData: proc(data: openArray[byte])): Body =
  let format =
    case coding.strip.toLowerAscii
    of "gzip", "x-gzip": dfGzip
    of "deflate": dfZlib
    else:
      raise newException(ValueError, "unsupported Content-Encoding: " & coding)
  let decoder = initInflater(format, cap)
  Body(decoder: decoder, cap: cap, onData: onData, orRaw: format == dfZlib)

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
  if b.orRaw and result.used == 0: # no zlib header accepted yet
    for c in chunk.toOpenArray(0, at - 1):
      b.first.add c
  if result.state == fsDone and at < chunk.len:
    b.extra = true # if `isOk`, it is raw: zlib and gzip report `isTrailing` themselves

proc add(b: var Body, chunk: openArray[char]): bool =
  ## False: the body is refused, so stop reading. `finish` says why.
  let r = b.decode(chunk, final = false)
  not b.extra and (r.state != fsDone or r.status == isOk)

proc finish(b: var Body): InflateStatus =
  ## Call this only when the whole body has arrived.
  result = b.decode("", final = true).status
  if result == isOk and b.extra:
    result = isTrailing

# Your part: what to do with the bytes, and where the chunks come from.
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
    var over = initBody(coding, 1000, keep)
    doAssert not over.add(packed) # refused by the `add` that passes the cap
    doAssert run(coding, packed[0 ..< packed.len div 2], 777) == isTruncated
  for cut in 1 .. 4: # a raw body cut at each of its first bytes
    got = ""
    var cutBody = initBody("deflate", 1_000_000, keep)
    doAssert cutBody.add(raw[0 ..< cut]) and cutBody.add(raw[cut .. ^1])
    doAssert cutBody.finish() == isOk and got == text
  var b = initBody("deflate", 1_000_000, keep)
  doAssert not b.add(raw & "x") and b.finish() == isTrailing
  doAssertRaises(ValueError): discard initBody("br", 1000, keep)
```

## Why it is read this way

A raw stream has no checksum, so a decoder can return `isOk` even if the bytes were damaged.

Raw Deflate can begin like a zlib header, though not as zlib writes it. It is then read as zlib
and fails, unless that header names a dictionary: then it is tried again as raw. So a zlib body
that needs a dictionary ends in `isBadStored` or the like, not `isBadHeader`.

## Around the decoder

A body ends by its length, its last chunk, or, when a response has neither, the close of the
connection. If the connection drops before the length or last chunk says so, do not call
`finish`: see [Say when the input ends](large-files.md#say-when-the-input-ends). What `onData`
gets is [unverified until the end](large-files.md#output-is-unverified-until-the-end), and `cap`
does not bound [the compressed bytes](uploads.md#what-the-cap-covers).
[Limits and errors](../limits.md) explains each status. To compress a response, see
[Answer with a compressed body](http-response.md),
[Compress bytes or text](compress.md), or [in pieces](compress-large.md) as you send it.
