# Read a .gz file line by line

Use `gzLines` to read a compressed log or data dump one line at a time. It reads all
gzip members as one stream. It handles LF and CRLF line endings, keeps empty lines,
and reads a last line even if it has no line ending.

Run it as `./yourprogram my.gz`.

```nim
import std/[os, strutils, syncio]
import nimDeflate

iterator gzLines(path: string, maxLine = 1 shl 20, limit = int64.high): string =
  proc checkLength(size: int) =
    if size > maxLine:
      raise newException(IOError, path & ": line exceeds maxLine of " & $maxLine & " bytes")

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
      let part = output.substr(start, stop - 1)
      # A CR at the end of a buffer may be the first half of CRLF.
      let cr = if part.len > 0: part.endsWith('\r') else: line.endsWith('\r')
      checkLength(line.len + part.len - ord(cr))
      line.add(part)
      if found >= 0:
        line.removeSuffix("\r")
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
    checkLength(line.len) # A final CR without LF counts as data.
    yield move(line)

for path in commandLineParams():
  for line in gzLines(path):
    echo line
```

Build it with `nim c -d:release yourprogram.nim`.

[Unpack a file larger than memory](large-files.md) explains the two 64 KiB buffers and
how the loop calls `feed`. Leaving the loop with `break` closes the file. To write a .gz
file, see [Compress a file larger than memory](compress-large.md).

## What can go wrong

- If the file is cut short or damaged, the loop yields the complete lines it could
  read, then raises `IOError` with the file name and the reason. The checksum
  is checked as each member ends. Read to the end before treating the data as verified.
  A cut exactly between members leaves a valid, shorter gzip file.
- See [Limits and errors](../limits.md) for the meaning of each error code.
- `maxLine` limits each line to 1 MiB by default, excluding the line ending.
  `limit` caps the total bytes of text across all members, including line endings.

If you need more speed, [gzfast](https://github.com/telatin/gzfast) is a separate project
that reads .gz files with several threads.
