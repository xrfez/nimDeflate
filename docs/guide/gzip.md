# Write and read gzip

```nim
import nimDeflate

var packed = gzip("h")
addGzip(packed, "i")
let decoded = gunzip(packed, limit = 100)
if decoded.ok:
  echo decoded.toString # hi
else:
  echo describe(decoded.status)

doAssert decoded.ok and decoded.toString == "hi" and decoded.used == packed.len,
  "gzip round trip"
```

`gzip` writes a deterministic member with a fixed header and no filename or timestamp.

`gunzip` reads all members of a gzip file into one output. The limit and optional
`sizeHint` count bytes across all members. If a later member fails, `data` still
holds the earlier output and the bytes decoded before the error. See
[Limits and errors](../limits.md) for the trailer and padding rules.
