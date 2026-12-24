# Decode with a size limit

For an unknown size, `inflate` grows a byte sequence up to a limit you choose.
An optional `sizeHint` estimates the decoded byte count without changing the limit.

```nim
import nimDeflate

let data = [byte('h'), byte('i')]
let packed = deflate(data)
let decoded = inflate(packed, limit = 100, sizeHint = 2)
if decoded.ok:
  echo char(decoded.data[0]), char(decoded.data[1]) # hi
else:
  echo describe(decoded.status)

doAssert decoded.ok and decoded.data == @[byte('h'), byte('i')], "zlib round trip"

let limited = inflate(packed, limit = 1)
if not limited.ok:
  echo describe(limited.status)
doAssert limited.status == isTooLong and limited.data == @[byte('h')], "output limit"
doAssert describe(limited.status) == "the data is longer than it should be", "status text"
```

Even on failure, `data` holds the bytes decoded so far. See
[Limits and errors](../limits.md) to tell when the bytes are unverified.

For raw Deflate with an unknown decoded size, use `inflateRaw` with the same output limit.

```nim
import nimDeflate

let payload = @[byte('h'), byte('i')]
let raw = deflateRaw(payload)
let decoded = inflateRaw(raw, limit = 100)
doAssert decoded.ok and decoded.data == payload, "raw Deflate round trip"
```
