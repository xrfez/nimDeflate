# Decode into a buffer

For a known decoded size, `inflateInto` fills a buffer of that exact size without
heap allocation. Pass an empty buffer for a stream that decodes to zero bytes.

```nim
import nimDeflate

let src = [0x78'u8, 0x9C, 0x4B, 0x04, 0x00, 0x00, 0x62, 0x00, 0x62]
var dst: array[1, byte]
let decoded = inflateInto(src, dst)
if decoded.ok:
  echo char(dst[0]) # a
else:
  echo describe(decoded.status)

doAssert decoded.ok and dst == [byte('a')], "buffer decode"
```

Use `inflateRawInto` for raw Deflate and `gunzipInto` for gzip.

If the output size differs from the buffer size, check `status` and use
`written` to find how many bytes were placed in the buffer. See
[Limits and errors](../limits.md) for the buffer and checksum rules.
