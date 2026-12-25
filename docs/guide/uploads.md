# Unpack an upload under a cap

A small upload can decode to far more than your disk holds, and it can be damaged or cut.
The program below writes at most 100 MB per upload and keeps a file only when the whole
stream has passed its checks. `receive` asks `body` for one chunk at a time and holds that
chunk and one buffer of 64 KiB. Your server's chunks go in as `body`: an iterator that
yields each piece as it reads it from the request.

```nim
import std/[os, strutils, syncio]
import nimDeflate

const Cap = 100'i64 * 1000 * 1000 # the most decoded bytes one upload may write

proc decode(body: iterator (): string, dst: File): InflateStatus =
  var s = initInflater(dfGzip, Cap)
  var output: array[65536, byte]
  var chunk = ""
  var first = 0 # chunk[first .. ^1] is still to be decoded
  var final = false
  while true:
    let r = s.feed(chunk.toOpenArray(first, chunk.high), output, final)
    first += r.consumed
    if r.written > 0 and dst.writeBytes(output, 0, r.written) != r.written:
      raise newException(IOError, "short write")
    case r.state
    of fsNeedOutput:
      discard # output is free again: offer the rest of the chunk
    of fsNeedInput:
      first = 0
      chunk = body()
      final = body.finished # the body has ended, and chunk is empty
    of fsDone:
      return r.status # a failure leaves the rest of the body unread

proc receive(body: iterator (): string, target: string): InflateStatus =
  ## `target` is a name your server makes, a new one for each upload.
  let part = target & ".part"
  defer: removeFile(part) # also when `body` or a write raises
  block:
    # Unbuffered, so that a failed write raises here and is not lost at close.
    let dst = open(part, fmWrite, bufSize = 0)
    defer: dst.close()
    result = decode(body, dst)
  if result == isOk:
    moveFile(part, target)

var taken = 0 # chunks asked of the bodies below

proc arriving(data: string, times = 1): iterator (): string =
  ## A body of `data`, `times` over, in chunks of 0, 1, 7 and up to 4096 bytes.
  result = iterator (): string =
    for _ in 1 .. times:
      var at = 0
      while at < data.len:
        let n = min([0, 1, 7, 4096][taken mod 4], data.len - at)
        inc taken
        yield data[at ..< at + n]
        at += n

proc refused(body: iterator (): string): InflateStatus =
  result = receive(body, "bad.txt")
  doAssert not fileExists("bad.txt") and not fileExists("bad.txt.part")

let text = "one line of an upload\n".repeat(10_000)
var good = ""
good.addGzip(text)
doAssert receive(arriving(good), "good.txt") == isOk
doAssert readFile("good.txt") == text

var megabyte = "" # one gzip member; members in a row decode as one output
megabyte.addGzip(repeat('\0', 1_000_000))
taken = 0
doAssert refused(arriving(megabyte, times = 1000)) == isTooLong
doAssert taken <= 101 * 4 # stopped in the 101st member of 1000

var damaged = good
damaged[^5] = char(damaged[^5].ord xor 1) # in the stored CRC-32
doAssert refused(arriving(damaged)) == isBadChecksum
doAssert refused(arriving(good[0 ..< good.len div 2])) == isTruncated
```

## What the cap covers

`Cap` counts the decoded bytes of the whole upload, all gzip members together. It does not
count the compressed bytes that arrive: empty members and zero padding add nothing to the
output, so a body of them can go on for ever. Limit the size of a request and the time it may
take in your server.

`body` must end only once the whole message has arrived, and raise if the connection drops:
a gzip file cut between two members is [a valid shorter one](large-files.md#say-when-the-input-ends).

## What to do with the result

Do not let anything read the file before the status is `isOk`: the
[output is unverified until the end](large-files.md#output-is-unverified-until-the-end).
A process that is killed leaves its `.part` file; remove old ones when the server starts.

Every other status from `receive` is about the bytes that were sent, so you may tell the
sender: `describe(status)` gives the words, and [Limits and errors](../limits.md) says what
each means. An exception is a fault on your side or of the connection; keep its message to
your log.

A gzip header can carry a file name. It is the sender's text, and it is never used here:
nimDeflate skips it and does not give it back.
