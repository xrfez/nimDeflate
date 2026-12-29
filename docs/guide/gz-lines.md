# Read a .gz file line by line

Use `gzLines` to read a compressed log or data dump one line at a time. It reads all
gzip members as one stream. It handles LF and CRLF line endings, keeps empty lines,
and reads a last line even if it has no line ending.

Run this example in an empty folder. To read your own file, remove the lines that build
and write `packed`, and set `path` to your file name.

```nim
import std/[strutils, syncio]
import nimDeflate

iterator gzLines(path: string, limit: int64): string =
  let file = open(path)
  defer:
    file.close()
  var decoder = initInflater(dfGzip, limit)
  var input, output: array[65536, byte]
  var first = 0
  var n = file.readBytes(input, 0, input.len)
  var line = ""
  while true:
    let step = decoder.feed(input.toOpenArray(first, n - 1), output, final = n == 0)
    first += step.consumed
    for i in 0 ..< step.written:
      let ch = char(output[i])
      if ch == '\n':
        if line.endsWith('\r'):
          line.setLen(line.len - 1)
        yield move(line)
      else:
        line.add(ch)
    case step.state
    of fsNeedOutput:
      discard
    of fsNeedInput:
      first = 0
      n = file.readBytes(input, 0, input.len)
    of fsDone:
      if not step.ok:
        raise newException(IOError, path & ": " & $step.status)
      break
  if line.len > 0:
    yield move(line)

let path = "example.gz"
var packed = ""
packed.addGzip("first\r\n\n")
packed.addGzip("last")
writeFile(path, packed)
for line in gzLines(path, 8'i64 shl 30):
  echo line
```

[Unpack a file larger than memory](large-files.md) explains the two 64 KiB buffers and
how the loop calls `feed`. Leaving the loop with `break` closes the file.

## What can go wrong

- If the file is cut short or damaged, the loop yields the complete lines it could
  read, then raises `IOError` with the file name and decoder status. The checksum
  is checked as each member ends. Read to the end before treating the data as verified.
  A cut exactly between members leaves a valid, shorter gzip file.
- `limit` caps the total number of decoded bytes across all members. The loop raises
  with `isTooLong` if the file would exceed that cap. The line being read can grow
  up to `limit`. If that would use too much memory, check `line.len` before
  `line.add(ch)` and raise when a line would exceed your own byte limit.

`gzfast` can read gzip files using several threads.
