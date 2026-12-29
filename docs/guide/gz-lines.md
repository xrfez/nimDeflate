# Read a .gz file line by line

Use `gzLines` to read a compressed log or data dump one line at a time. It reads all
gzip members as one stream. It handles LF and CRLF line endings, keeps empty lines,
and reads a last line even if it has no line ending.

To read your own file, change the name in the last loop. The two lines above that loop
write a small `example.gz` and check what `gzLines` reads from it; you can remove them.

```nim
import std/[sequtils, strutils, syncio]
import nimDeflate

iterator gzLines(path: string, limit: int64): string =
  let file = open(path)
  defer:
    file.close()
  var decoder = initInflater(dfGzip, limit)
  var input: array[65536, byte]
  var output = newString(65536)
  var first = 0
  var n = file.readBytes(input, 0, input.len)
  var line = ""
  while true:
    let step = decoder.feed(
      input.toOpenArray(first, n - 1),
      output.toOpenArrayByte(0, output.high),
      final = n == 0,
    )
    first += step.consumed
    var start = 0
    while start < step.written:
      let found = output.find('\n', start, step.written - 1)
      let stop = if found < 0: step.written else: found
      line.add(output.substr(start, stop - 1))
      if found >= 0:
        line.removeSuffix("\r") # only now: `\r` may have come with the buffer before
        yield move(line)
      start = stop + 1
    case step.state
    of fsNeedOutput:
      discard
    of fsNeedInput:
      first = 0
      n = file.readBytes(input, 0, input.len)
    of fsDone:
      if not step.ok:
        let reason = describe(step.status) & " (" & $step.status & ")"
        raise newException(IOError, path & ": " & reason)
      break
  if line.len > 0:
    yield move(line)

writeFile("example.gz", gzip("first\r\n\n") & gzip("last"))
doAssert toSeq(gzLines("example.gz", limit = 100)) == @["first", "", "last"]

for line in gzLines("example.gz", limit = 8'i64 shl 30): # at most 8 GiB of text
  echo line
```

Build it with `nim c -d:release yourprogram.nim`: without `-d:release` it
takes about 8 times as long.

[Unpack a file larger than memory](large-files.md) explains the two 64 KiB buffers and
how the loop calls `feed`. Leaving the loop with `break` closes the file. To write a .gz
file, see [Compress a file larger than memory](compress-large.md).

## What can go wrong

- If the file is cut short or damaged, the loop yields the complete lines it could
  read, then raises `IOError` with the file name and the reason. The checksum
  is checked as each member ends. Read to the end before treating the data as verified.
  A cut exactly between members leaves a valid, shorter gzip file.
- A file that is not gzip raises with `isBadHeader`, before any line. Other bytes after the
  last member raise with `isTrailing`: the lines before them are verified, but a last
  line without a line ending is not yielded. [Limits and errors](../limits.md) explains
  every status.
- `limit` caps the total number of decoded bytes across all members. The loop raises
  with `isTooLong` if the file would exceed that cap. The line being read can grow
  up to `limit`. If that would use too much memory, check `line.len + stop - start` before
  `line.add` and raise when it exceeds your own limit for one line.

If you need more speed, [gzfast](https://github.com/telatin/gzfast) is a separate project
that reads .gz files with several threads.
