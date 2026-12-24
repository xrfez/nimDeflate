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

The append calls write one complete stream or gzip member at the end of a `string` or `seq[byte]`.
For independent zlib or raw Deflate streams, record their offsets so the reader can pass each stream separately.
For gzip, see [how gzip members are read](gzip.md).

This example packs two text records as separate zlib streams in a string buffer for a file.
Both are given and read back as text.

```nim
import nimDeflate

var packed = ""
addDeflate(packed, "hi")
let split = packed.len
addDeflate(packed, "bye", level = 1)

let first = inflate(packed.toOpenArray(0, split - 1), limit = 2)
let second = inflate(packed.toOpenArray(split, packed.high), limit = 3)
doAssert first.ok and first.toString == "hi", "first record"
doAssert second.ok and second.toString == "bye", "second record"
```

`toOpenArray` passes each record without copying it. `toString` copies the decoded bytes into a
new `string`, whatever the status, so check `ok` first.

The limits and `split` come from the original texts and a local variable, which a program that
opens the file later lacks. Store those sizes beside the records, or choose a limit
([decode with a size limit](unknown-size.md)).

The append calls avoid a temporary compressed result, though growing `dst` may reallocate its storage.
The whole `src` has to be in memory. The compressor reads it in place, or copies it first when
it is `dst` or a slice of `dst`.
See [output and buffers](../limits.md#output-and-buffers) and [common mistakes](../limits.md#common-mistakes).
The [buffer guide](into-a-buffer.md) shows a byte sequence with a raw Deflate stream.
