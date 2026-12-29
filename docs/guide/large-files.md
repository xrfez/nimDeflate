# Unpack a file larger than memory

`feed` decodes a stream a buffer at a time. You read the input and write the output; the
decoder keeps its place and its history in an `Inflater` of at most 48 KiB, and allocates
nothing. Make one with `initInflater` for each stream, giving the format (`dfGzip`, `dfZlib`
or `dfRaw`) and the largest output you accept. The other direction is
[Compress a file larger than memory](compress-large.md).

This program unpacks a gzip file through two buffers of 64 KiB. It writes to a second file
and gives that file the result's name only after `isOk`. It first writes a small input of
its own. To work with the lines directly, see [Read a .gz file line by line](gz-lines.md).

```nim
import std/[os, strutils, syncio]
import nimDeflate

const Limit = 64'i64 shl 30 # 64 GiB: the largest output you are prepared to write

proc copyDecoded(src, dst: File): InflateStatus =
  var s = initInflater(dfGzip, Limit)
  var input, output: array[65536, byte]
  var first, n = 0 # input[first ..< n] is still to be decoded
  var final = false
  while true:
    let r = s.feed(input.toOpenArray(first, n - 1), output, final)
    first += r.consumed
    if r.written > 0 and dst.writeBytes(output, 0, r.written) != r.written:
      raise newException(IOError, "short write")
    case r.state
    of fsNeedOutput:
      discard # output is free again: offer the rest of the input
    of fsNeedInput:
      first = 0
      n = src.readBytes(input, 0, input.len)
      final = n == 0 # the file has ended
    of fsDone:
      return r.status

proc unpack(packed, target: string): InflateStatus =
  let src = open(packed)
  defer: src.close()
  let part = target & ".part"
  defer: removeFile(part) # nothing is left of it after the move
  block:
    # Unbuffered, so that a failed write raises here and is not lost at close.
    let dst = open(part, fmWrite, bufSize = 0)
    defer: dst.close()
    result = copyDecoded(src, dst)
  if result == isOk:
    moveFile(part, target)

let text = "one line of a large file\n".repeat(10_000)
# Level 0 stores the bytes, so the input too takes several reads.
let packed = gzip(text, level = 0)
writeFile("big.gz", packed)
let status = unpack("big.gz", "big.txt")
echo describe(status)
doAssert status == isOk and readFile("big.txt") == text

writeFile("cut.gz", packed[0 ..< packed.len - 4])
doAssert unpack("cut.gz", "cut.txt") == isNoChecksum
doAssert not fileExists("cut.txt") and not fileExists("cut.txt.part")
```

Decoding in pieces takes longer than one whole-buffer call: about 1.4 times on text with
4 KiB buffers. With 64 KiB it measured 1.2 times, or 1.5 on data that did not compress.
To keep the extra time down, make both the input and the output buffer 64 KiB.

After each call, take the `written` bytes from the start of `output` and advance the input
by `consumed`. On `fsNeedOutput`, call again with the input not yet consumed, even if that
is empty, and the same `final`. `used` and `total` count the whole stream instead: the input
offset reached and the bytes written so far.

## What can go wrong

### Say when the input ends

A zlib or gzip stream is `isOk` only after a call with `final = true`, since more bytes
could follow: another gzip member, or junk. Pass it with the last input, or with empty
input once a read returns nothing. A read that returns less than you asked for does not by
itself mean the end. With `final`, a cut stream ends in `isTruncated` or `isNoChecksum`;
without it, `feed` keeps asking for input. A raw stream is done at its final block, with or
without `final`, and leaves what follows to you.

A gzip file may hold several members, so one cut exactly at the end of a member is a shorter
valid file: it ends in `isOk`. Where that matters, compare `total` or a digest of the output
with a value you got separately, such as the length your protocol states.

### Bound the output

A small input can decode to far more than your disk holds. The limit counts all output of
the stream, every gzip member together. A stream that would pass it ends in `isTooLong`,
after `feed` has written exactly up to the limit. Set it from what you can afford, not from
a size the input claims.

### Output is unverified until the end

The bytes are handed to you before their checksum can be checked. A later call can still
report damage, so keep them apart from good data, as the program does, until the status is
`isOk` or `isTrailing`. `status` may be read at any time: until `state` is `fsDone` it is
`isTruncated`. `ok(r)` is true only for a finished stream with `isOk`.

### A connection that stays open

No read returns nothing while the connection lives, so take the end of the message from
your protocol, such as a length or a closing frame. Pass only that message's bytes, then
`final = true`:

```nim
import nimDeflate

let message = "ping"
let packed = gzip(message)

var s: Inflater = initInflater(dfGzip, limit = 1024)
var output: array[1024, byte]
var r: FeedResult = s.feed(packed, output)
doAssert r.state == fsNeedInput and not r.ok # every byte is here, but it may not be all
doAssert r.written == message.len # take them now: the next call starts at output[0]
r = s.feed([], output, final = true) # the protocol says the message ended
doAssert r.ok
```

### Bytes after the stream

`isTrailing` means that something other than another gzip member or zero padding follows a
verified member, or that any byte follows a zlib stream. What was written, in this call too,
is verified, and `used` is where the extra bytes begin. The program above rejects such a
file; if your format allows a suffix, accept `isTrailing` there.

[Limits and errors](../limits.md) says what every status means.
