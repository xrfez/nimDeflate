# Compress bytes or text

Use the format required by the file, container or protocol that will carry the data.

| Format | Return a `seq[byte]` | Append to a buffer | What reads it |
|---|---|---|---|
| zlib | `deflate` | `addDeflate` | `inflate` or a zlib reader, such as a PNG decoder |
| Raw Deflate | `deflateRaw` | `addDeflateRaw` | `inflateRaw` or a reader that expects bare Deflate blocks |
| gzip | `gzip` | `addGzip` | `gunzip` or a `.gz` reader |

The bytes around the stream in an image or a document are in
[Write a PNG file or a PDF stream](png.md).

Level 0 stores the input without compression, and level 1 spends the least time looking for
matches. Level 6 is the default.
Level 9 searches the most and is usually the slowest setting, with the extra search often yielding smaller output.

The append calls write one complete stream or gzip member at the end of a `string` or `seq[byte]`.
For independent zlib or raw Deflate streams, record their offsets so the reader can pass each stream separately.
For gzip, see [how gzip members are read](gzip.md).

This example packs three text records, one of them empty, as separate zlib streams in a string
buffer for a file. All are given and read back as text.

```nim
import nimDeflate

var packed = ""
addDeflate(packed, "hi")
let split = packed.len
addDeflate(packed, "bye", level = 1)
let split2 = packed.len
addDeflate(packed, "")

let first = inflate(packed.toOpenArray(0, split - 1), limit = 2)
let second = inflate(packed.toOpenArray(split, split2 - 1), limit = 3)
let empty = inflate(packed.toOpenArray(split2, packed.high), limit = 0)
doAssert first.ok and first.toString == "hi", "first record"
doAssert second.ok and second.toString == "bye", "second record"
doAssert empty.ok and empty.toString == "", "empty record"
```

`toOpenArray` passes each record without copying it. `toString` copies the decoded bytes into a
new `string`, whatever the status, so check `ok` first.

The limits, `split` and `split2` come from the original texts and local variables, which a
program that opens the file later lacks. Store each offset and decoded size beside the file, or
choose a limit ([decode with a size limit](unknown-size.md)). A limit replaces only the decoded
size, never an offset: decoding the whole buffer in one call with limit 100 returns only `hi`,
with `isTrailing` and `used` 10.

The append calls avoid a temporary compressed result, though growing the buffer may reallocate its
storage. The compressor reads the input in place, or copies it first when it is the buffer or a
slice of the buffer. Every call on this page needs the whole input in memory: for a larger file, or
a connection that stays open, [compress it in pieces](compress-large.md).
See [output and buffers](../limits.md#output-and-buffers) and [common mistakes](../limits.md#common-mistakes).
The [buffer guide](into-a-buffer.md) shows a byte sequence with a raw Deflate stream.

To store a compression call in a variable, give its byte form an explicit proc type.
Assigning `gzip` directly to a proc type for text gives a type mismatch. Use a wrapper
for text, as in the second assignment below.

```nim
import nimDeflate

let pack: proc(src: openArray[byte], level: range[0 .. 9]): seq[byte] {.
  nimcall, raises: []
.} = gzip
let packText = proc (s: string): seq[byte] = gzip(s)
doAssert pack([byte('h'), byte('i')], 6) == packText("hi")
```
