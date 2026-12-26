# Write a PNG file or a PDF stream

Both formats hold zlib streams, which `deflate` and `addDeflate` write. nimDeflate does not
read or write PNG or PDF files itself: the few bytes around the stream are your code, shown here.

## A PNG file

A PNG file is a signature of 8 bytes and then chunks: `IHDR` with the size and kind of the
picture, `IDAT` with the pixels and `IEND`. A chunk is the length of its data, a type of four
letters, the data, and the [CRC-32](../api.md#crc32) of type and data. Numbers are big-endian.

The data of `IDAT` is one zlib stream of the rows, top to bottom. Each row begins with a byte
that names its filter: what was subtracted from the row's bytes before compression.

The program writes an RGB picture of 256 by 192 pixels, a colour gradient, to `gradient.png`,
and reads the file back.

```nim
import std/syncio
import nimDeflate

const
  Signature = "\x89PNG\r\n\x1a\n"
  Width = 256
  Height = 192

type Filter = enum
  ftNone ## 0: the bytes as they are
  ftSub ## 1: minus the byte of the pixel to the left
  ftUp ## 2: minus the byte of the pixel above

proc filtered(pixels: string, filter: Filter): string =
  ## The rows of an RGB picture, 3 bytes for each pixel, each behind its filter byte.
  const Stride = 3 * Width
  for i, value in pixels:
    let x = i mod Stride
    if x == 0:
      result.add char(ord(filter))
    let base =
      case filter
      of ftNone: '\0'
      of ftSub: (if x >= 3: pixels[i - 3] else: '\0')
      of ftUp: (if i >= Stride: pixels[i - Stride] else: '\0')
    result.add char((ord(value) - ord(base)) and 0xFF)

proc addNumber(dst: var string, n: uint32) =
  ## Appends `n` in 4 bytes, big-endian.
  for shift in [24, 16, 8, 0]:
    dst.add char((n shr shift) and 0xFF)

proc addChunk(png: var string, kind, data: string) =
  png.addNumber uint32(data.len) # the data only, not the type or the CRC
  png.add kind
  png.add data
  png.addNumber crc32(data, crc32(kind)) # over the type and then the data

proc encode(rows: string): string =
  var header = ""
  header.addNumber Width
  header.addNumber Height
  # 8 bits a sample, colour type 2 (RGB), then compression, filter method, no interlace
  header.add "\x08\x02\x00\x00\x00"
  var packed = ""
  packed.addDeflate(rows) # zlib, as PNG wants it
  result = Signature
  result.addChunk("IHDR", header)
  result.addChunk("IDAT", packed)
  result.addChunk("IEND", "")

proc number(s: string, at: int): uint32 =
  ## The big-endian number in the 4 bytes at `at`.
  for i in at ..< at + 4:
    result = result shl 8 or uint32(ord(s[i]))

proc check(path: string, rows: string) =
  ## Reads back a file that `encode` wrote. It is not a reader for PNG files of others.
  let png = readFile(path)
  doAssert png[0 ..< Signature.len] == Signature
  var at = Signature.len
  var packed = ""
  while at < png.len:
    let length = int(png.number(at))
    let kind = png[at + 4 ..< at + 8]
    let data = png[at + 8 ..< at + 8 + length]
    doAssert png.number(at + 8 + length) == crc32(data, crc32(kind)), "bad CRC in " & kind
    echo kind, ": ", length, " bytes of data"
    if kind == "IDAT":
      packed.add data
    at += 12 + length
  let unpacked = inflate(packed, limit = rows.len)
  doAssert unpacked.ok and unpacked.toString == rows
  echo path, ": ", png.len, " bytes, IDAT unpacks to the ", rows.len, " bytes of the rows"

var pixels = ""
for y in 0 ..< Height:
  for x in 0 ..< Width:
    pixels.add char(x) # red grows to the right
    pixels.add char(y) # green grows downwards
    pixels.add char((x + y) div 2) # blue grows along the diagonal

let rows = filtered(pixels, ftSub)
writeFile("gradient.png", encode(rows))
check("gradient.png", rows)

block: # checks of this page: not needed in your program
  doAssert readFile("gradient.png").len == 1078
  doAssert encode(filtered(pixels, ftNone)).len == 135_933
  doAssert encode(filtered(pixels, ftUp)).len == 1407
  let written = readFile("gradient.png")
  doAssert written.number(16) == uint32(Width) and written.number(20) == uint32(Height)
```

It prints:

```text
IHDR: 13 bytes of data
IDAT: 1021 bytes of data
IEND: 0 bytes of data
gradient.png: 1078 bytes, IDAT unpacks to the 147648 bytes of the rows
```

## Which filter byte

The filter changes the size, never the picture. This gradient, at the default level, gives:

| Filter byte on every row | Good for | Size of this file |
|---|---|---|
| 0, none | flat colours, text, patterns that repeat exactly | 135933 bytes |
| 1, left | colours that change little from left to right | 1078 bytes |
| 2, above | rows much like the row above | 1407 bytes |

Each row may name a filter of its own, and there are two more: 3 (the average of left and above)
and 4 (Paeth). Where you cannot tell, compress your picture each way and compare.

## A picture larger than memory

`IDAT` may be several chunks in a row: together they hold one zlib stream, cut at any byte. So a
[`Deflater`](compress-large.md) can take the picture a row at a time, and what comes out goes to
the file at once. This program writes 200 by 150 pixels of noise, which does not pack, to
`noise.png`.

```nim
import std/[random, syncio]
import nimDeflate

const
  Signature = "\x89PNG\r\n\x1a\n"
  Width = 200
  Height = 150
  Unpacked = Height * (1 + 3 * Width) # the rows, each behind its filter byte

proc addNumber(dst: var string, n: uint32) =
  ## Appends `n` in 4 bytes, big-endian.
  for shift in [24, 16, 8, 0]:
    dst.add char((n shr shift) and 0xFF)

proc writeChunk(png: File, kind: string, data: openArray[byte]) =
  var chunk = ""
  chunk.addNumber uint32(data.len)
  chunk.add kind
  for value in data:
    chunk.add char(value)
  chunk.addNumber crc32(chunk.toOpenArrayByte(4, chunk.high)) # type and data
  png.write chunk

proc pack(s: var Deflater, png: File, src: openArray[byte], final = false): FeedResult =
  ## Feeds all of `src` and writes what comes out as `IDAT` chunks.
  var buffer: array[256, byte] # small only to show several chunks: a program takes 65536
  var at = 0 # src[at .. ^1] is still to be fed
  while true:
    result = s.feed(src.toOpenArray(at, src.high), buffer, final)
    at += result.consumed
    if result.written > 0:
      png.writeChunk("IDAT", buffer.toOpenArray(0, result.written - 1))
    if result.state != fsNeedOutput:
      break

proc nextRow(noise: var Rand): seq[byte] =
  result = newSeq[byte](1 + 3 * Width) # the first byte stays 0: no filter
  for i in 1 ..< result.len:
    result[i] = byte(noise.rand(255))

# Unbuffered, so that a failed write raises here and is not lost at close.
let png = open("noise.png", fmWrite, bufSize = 0)
png.write Signature
var header = ""
header.addNumber Width
header.addNumber Height
header.add "\x08\x02\x00\x00\x00" # 8 bits a sample, RGB, no interlace
png.writeChunk("IHDR", header.toOpenArrayByte(0, header.high))
var s = initDeflater(dfZlib)
var noise = initRand(1)
for y in 0 ..< Height:
  discard s.pack(png, nextRow(noise))
let last = s.pack(png, [], final = true)
doAssert last.used == Unpacked, "a row was fed short or twice"
png.writeChunk("IEND", [])
png.close()

block: # checks of this page: not needed in your program
  proc number(s: string, at: int): uint32 =
    for i in at ..< at + 4:
      result = result shl 8 or uint32(ord(s[i]))

  let written = readFile("noise.png")
  doAssert written[0 ..< Signature.len] == Signature
  doAssert written.number(16) == uint32(Width) and written.number(20) == uint32(Height)
  var at = Signature.len
  var packed = ""
  while at < written.len:
    let length = int(written.number(at))
    let body = written[at + 4 ..< at + 8 + length] # type and data
    doAssert written.number(at + 8 + length) == crc32(body)
    if body[0 ..< 4] == "IDAT":
      packed.add body[4 .. ^1]
    at += 12 + length
  let got = inflate(packed, limit = Unpacked)
  var again = initRand(1)
  var rows: seq[byte] = @[]
  for y in 0 ..< Height:
    rows.add nextRow(again)
  doAssert got.ok and got.data == rows
```

`used` counts the bytes the stream has taken. A row fed short or twice raises nothing and every
CRC holds, so compare it with the size of the rows. For filter 2, keep the pixels of the row above,
as they were before filtering (zeros for the first row), and set the first byte to 2.

## A compressed stream in a PDF

A stream marked `/FlateDecode` holds what `deflate` gives: zlib, not raw Deflate. `/Length` is
the number of compressed bytes. This writes one stream object; the header, the other objects
and the cross-reference table of the file are yours. That table needs `pdf.len` from before each
object, its offset.

```nim
import std/strutils
import nimDeflate

proc addStream(pdf: var string, number: int, content: string) =
  ## Appends object `number`: `content` as a compressed stream.
  var packed = ""
  packed.addDeflate(content)
  pdf.add $number & " 0 obj\n<< /Length " & $packed.len & " /Filter /FlateDecode >>\nstream\n"
  pdf.add packed
  pdf.add "\nendstream\nendobj\n" # this first line end is not counted in /Length

let content = "BT /F1 24 Tf 72 720 Td (Hello) Tj ET\n"
var pdf = "%PDF-1.7\n"
pdf.addStream(4, content)

block: # checks of this page: not needed in your program
  let first = pdf.find("stream\n") + len("stream\n")
  let last = pdf.find("\nendstream") - 1
  doAssert "/Length " & $(last - first + 1) & " " in pdf
  let got = inflate(pdf[first .. last], limit = content.len)
  doAssert got.ok and got.toString == content
```

## When a reader refuses the file

| Mistake | What is right |
|---|---|
| `deflateRaw` or `gzip` for `IDAT` or `/FlateDecode` | `deflate` or `addDeflate`: both formats want zlib |
| CRC-32 over the data only | over the type and then the data: `crc32(data, crc32(kind))` |
| A chunk length that counts the type or the CRC | the length of the data alone |
| Numbers written little-endian, as the machine holds them | big-endian, the highest byte first |
| `adler32` in place of `crc32`, or the other way round | a PNG chunk ends in a CRC-32; the Adler-32 at the end of a zlib stream is already written by `deflate` |
