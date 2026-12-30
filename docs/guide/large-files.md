# Unpack a file larger than memory

`feed` decodes a stream a buffer at a time. You read the input and write the output; the
decoder keeps its place and its history in an `Inflater` of at most 48 KiB, and allocates
nothing. Make one with `initInflater` for each stream, giving the format (`dfGzip`, `dfZlib`
or `dfRaw`) and the largest output you accept. The other direction is
[Compress a file larger than memory](compress-large.md).

Save this program as `unpack.nim`, build with `nim c -d:release unpack.nim`, and run
`./unpack my.gz my.txt`. It uses two 64 KiB buffers. Choose a target whose name and
`.part` name are both free.
To work with lines directly, see [Read a .gz file line by line](gz-lines.md).

```nim
import std/[os, syncio]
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

proc unpack(packed, target: string) =
  let part = target & ".part"
  for path in [target, part]:
    if fileExists(path) or dirExists(path):
      raise newException(IOError, "output already exists: " & path)
  let src = open(packed)
  defer: src.close()
  defer: removeFile(part)
  block:
    # Unbuffered, so that a failed write raises here and is not lost at close.
    let dst = open(part, fmWrite, bufSize = 0)
    defer: dst.close()
    let status = copyDecoded(src, dst)
    if status != isOk:
      raise newException(IOError, packed & ": " & describe(status) & " (" & $status & ")")
  moveFile(part, target)

if paramCount() == 0:
  echo "Usage: unpack source.gz target"
elif paramCount() != 2:
  quit("Usage: unpack source.gz target", QuitFailure)
else:
  try:
    unpack(paramStr(1), paramStr(2))
  except IOError, OSError:
    quit(getCurrentExceptionMsg(), QuitFailure)
```

To keep the extra time of decoding in pieces down, make both the input and the output buffer
64 KiB. With zlib streams on the two measured processors, text then took 1.10 to 1.18 times the
whole-buffer time, against 1.24 to 1.35 times with 4 KiB buffers. Noise, which does not
compress, took 0.99 to 1.07 times with 64 KiB. See the
[figures for each processor](../../bench/README.md#decompressing-in-pieces).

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

`feed` can write bytes before it checks their checksum. Do not use them before the status is
`isOk` or `isTrailing`. The program writes to `.part`, gives it the target name after `isOk`,
and removes it on failure. A killed run leaves its `.part`; delete it before you try again.
`status` is `isTruncated` until `state` is `fsDone`. `ok(r)` is true only for a finished stream
with `isOk`.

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
