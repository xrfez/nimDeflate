# Compress bytes or text

Use the format required by the file, container or protocol that will carry the data.

| Format | Return a `seq[byte]` | Append to a buffer | What reads it |
|---|---|---|---|
| zlib | `deflate` | `addDeflate` | `inflate` or a zlib reader, such as a PNG decoder |
| Raw Deflate | `deflateRaw` | `addDeflateRaw` | `inflateRaw` or a reader that expects bare Deflate blocks |
| gzip | `gzip` | `addGzip` | `gunzip` or a `.gz` reader |

Level 0 stores the input without compression, and level 1 spends the least time looking for matches.
Level 6 is the default.
Level 9 searches the most and is usually the slowest setting, with the extra search often yielding smaller output.

The append calls write one complete stream or gzip member at the end of a `string` or `seq[byte]`.
For independent zlib or raw Deflate streams, record their offsets so the reader can pass each stream separately.
For gzip, see [how gzip members are read](gzip.md).

This example packs two text records as separate zlib streams in a string buffer for a file.
`toOpenArrayByte` views the existing text as bytes without copying it.

```nim
import nimDeflate

let first = "hi"
let second = "bye"
var packed = ""
addDeflate(packed, first.toOpenArrayByte(0, first.high))
let split = packed.len
addDeflate(packed, second.toOpenArrayByte(0, second.high), level = 1)

let firstRecord = inflate(packed.toOpenArrayByte(0, split - 1), limit = first.len)
let secondRecord = inflate(packed.toOpenArrayByte(split, packed.high), limit = second.len)
doAssert firstRecord.ok and firstRecord.data == @[byte('h'), byte('i')], "first record"
doAssert secondRecord.ok and secondRecord.data == @[byte('b'), byte('y'), byte('e')], "second record"
var text = newString(firstRecord.data.len)
for i, b in firstRecord.data:
  text[i] = char(b)
doAssert text == first, "text of the first record"
```

`$decoded.data` gives `@[104, 105]`, not the text.

`limit` and `split` come from the original text and a local variable, which a program that
opens the file later lacks. Store those sizes beside the records, or choose a limit
([decode with a size limit](unknown-size.md)).

The append calls avoid a temporary compressed result, though growing `dst` may reallocate its storage.
Keep the whole `src` in memory for the duration of the call. The compressor reads it in place and
leaves it unchanged.
See [output and buffers](../limits.md#output-and-buffers) and [common mistakes](../limits.md#common-mistakes).
The [buffer guide](into-a-buffer.md) shows a byte sequence with a raw Deflate stream.
