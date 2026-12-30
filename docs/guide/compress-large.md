# Compress a file larger than memory

`initDeflater` starts a stream in a format (`dfGzip`, `dfZlib` or `dfRaw`) and `feed` compresses
it a buffer at a time. Save this program as `pack.nim`, build with `nim c -d:release pack.nim`,
and run `./pack my.txt my.txt.gz`. It uses two 64 KiB buffers. Choose a target whose name
and `.part` name are both free.

```nim
import std/[os, syncio]
import nimDeflate

proc copyCompressed(src, dst: File) =
  var s = initDeflater(dfGzip, level = 6)
  var input, output: array[65536, byte]
  var first, n = 0 # input[first ..< n] is still to be compressed
  var bytesRead = 0'i64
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
      bytesRead += n
      final = n == 0 # the file has ended
    of fsDone:
      if r.used != bytesRead:
        raise newException(IOError, "compressed " & $r.used & " of " & $bytesRead)
      break

proc pack(source, target: string) =
  let part = target & ".part"
  for path in [target, part]:
    if fileExists(path) or dirExists(path):
      raise newException(IOError, "output already exists: " & path)
  let src = open(source)
  defer: src.close()
  defer: removeFile(part)
  block:
    # Unbuffered, so that a failed write raises here and is not lost at close.
    let dst = open(part, fmWrite, bufSize = 0)
    defer: dst.close()
    copyCompressed(src, dst)
  moveFile(part, target)

if paramCount() == 0:
  echo "Usage: pack source target.gz"
elif paramCount() != 2:
  quit("Usage: pack source target.gz", QuitFailure)
else:
  try:
    pack(paramStr(1), paramStr(2))
  except IOError, OSError:
    quit(getCurrentExceptionMsg(), QuitFailure)
```

The program writes to `.part`, gives it the target name once complete, and removes it on failure.
A killed run leaves its `.part`; delete it before you try again.
Passing `final` too early or skipping input after `fsNeedOutput` can produce a valid, shorter
stream. Compare `used` at `fsDone` with the bytes you read or with the input length if known.

Each open stream holds about 560 KB; the [API](../api.md#nimdeflatedeflater) has level 0, the
bytes written and the cost of flushes. One stream is one [gzip member](gzip.md).

## A connection whose other side waits

`feed` may take megabytes before it gives the first block. `flush` hands out all input so far in
a form the reader can decode at once. Call it at the end of a message the other side waits for:

```nim
import nimDeflate

proc send(s: var Deflater, message: string, wire: var seq[byte]) =
  var output: array[4096, byte]
  var at = 0 # message[at .. ^1] is still to be compressed
  while at < message.len:
    let r = s.feed(message.toOpenArray(at, message.high), output)
    at += r.consumed
    wire.add output.toOpenArray(0, r.written - 1)
    if r.state == fsDone:
      raise newException(ValueError, "the stream has ended")
  var state = fsNeedOutput
  while state == fsNeedOutput:
    let r = s.flush(output) # again with fresh room, until it is through
    wire.add output.toOpenArray(0, r.written - 1)
    state = r.state

var s = initDeflater(dfRaw)
var wire: seq[byte] = @[] # stands for your connection
s.send("ping", wire)

block: # checks of this page: not needed in your program
  let sent = wire
  s.send("", wire)
  doAssert wire == sent and wire[^4 .. ^1] == @[0'u8, 0, 255, 255]
  let got = inflateRaw(wire, limit = 100)
  doAssert got.status == isTruncated and got.toString == "ping" # the stream is still open
  var none: array[0, byte]
  doAssert s.feed([], none, final = true).state == fsNeedOutput # the last bytes wait for room
  doAssertRaises(ValueError): s.send("more", wire)
  doAssert inflateRaw(wire, limit = 100).ok
```

Each flush makes the stream larger, so flush only where somebody waits, never for a file; with
nothing new it writes nothing but a header that is not out yet. The stream still ends with
`final`.
