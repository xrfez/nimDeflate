# Decode with a size limit

For an unknown size, `inflate` grows a byte sequence up to a limit you choose.
An optional `sizeHint` estimates the decoded byte count without changing the limit.

```nim
import nimDeflate

let packed = deflate("hi")
let decoded = inflate(packed, limit = 100, sizeHint = 2)
if decoded.ok:
  echo decoded.toString # hi
else:
  echo describe(decoded.status)

doAssert decoded.ok and decoded.toString == "hi", "zlib round trip"

let limited = inflate(packed, limit = 1)
if not limited.ok:
  echo describe(limited.status)
doAssert limited.status == isTooLong and limited.toString == "h", "output limit"
doAssert describe(limited.status) == "the data is longer than it should be", "status text"
```

Even on failure, `data` holds the bytes decoded so far. See
[Limits and errors](../limits.md) to tell when the bytes are unverified.

For raw Deflate with an unknown decoded size, use `inflateRaw` with the same output limit.

```nim
import nimDeflate

let raw = deflateRaw("hi")
let decoded = inflateRaw(raw, limit = 100)
doAssert decoded.ok and decoded.toString == "hi", "raw Deflate round trip"
```
