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
```

Even on failure, `data` holds the bytes decoded so far. For example, changing the
limit to 1 yields `isTooLong` and leaves just the byte for `h` in `data`. See
[Limits and errors](../limits.md) to tell when the bytes are unverified.

Use `addDeflate(dst, src)` to append a zlib stream directly to a string or byte sequence.
Use `deflateRaw` or `addDeflateRaw` to write raw Deflate and `inflateRaw` to read it.
