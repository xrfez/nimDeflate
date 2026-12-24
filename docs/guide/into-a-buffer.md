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

Use `inflateRawInto` when the container carries raw Deflate. Here the stream is appended after a
one-byte record type, and the decoder starts at the stream offset. The output buffer holds bytes;
`toOpenArrayByte` offers a `string` of the right size as one. It must not overlap the input.

```nim
import nimDeflate

var record = @[1'u8]
let start = record.len
addDeflateRaw(record, "hi")

var text = newString(2)
let decoded = inflateRawInto(
  record.toOpenArray(start, record.high), text.toOpenArrayByte(0, text.high)
)
doAssert decoded.ok and text == "hi", "raw Deflate into a buffer"
```

Use `gunzipInto` when the input is gzip and you know the total decoded size.

```nim
import nimDeflate

let packed = gzip("hi")
var dst: array[2, byte]
let decoded = gunzipInto(packed, dst)
doAssert decoded.ok and dst == [byte('h'), byte('i')], "gzip into a buffer"
```

If the output size differs from the buffer size, check `status` and use
`written` to find how many bytes were placed in the buffer. See
[Limits and errors](../limits.md) for the buffer and checksum rules.
