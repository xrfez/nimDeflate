# Write and read gzip

```nim
import nimDeflate

let data = [byte('h'), byte('i')]
let packed = gzip(data)
let decoded = gunzip(packed, limit = 100)
if decoded.ok:
  echo char(decoded.data[0]), char(decoded.data[1]) # hi
else:
  echo describe(decoded.status)

doAssert decoded.ok and decoded.data == @[byte('h'), byte('i')] and
  decoded.used == packed.len, "gzip round trip"
```

`gzip` writes a deterministic member with a fixed header and no filename or timestamp.
Use `addGzip(dst, src)` to append a member directly to a string or byte sequence.

`gunzip` reads all members of a gzip file into one output. The limit and optional
`sizeHint` count bytes across all members. If a later member fails, `data` still
holds the earlier output and the bytes decoded before the error. See
[Limits and errors](../limits.md) for the trailer and padding rules.
