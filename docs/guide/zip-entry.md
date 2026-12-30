# Read and write one ZIP entry

This guide is for programs that handle individual entries in ZIP files such as DOCX, XLSX, EPUB, and JAR.
For whole ZIP archives, use [zippy's `ziparchives`](https://github.com/guzba/zippy).

## Read and write the entry data

Take the compression method, compressed size, plain size and CRC-32 from the central
directory. The payload starts at the local header's offset plus 30, plus the name and extra
lengths of the local header (bytes 26 and 28 of it). The central directory's lengths can
differ. Pass exactly the compressed size in bytes of that payload to the reader below.
Method 8 uses raw Deflate. Method 0 stores the bytes as-is, so reading it is a copy. The
plain size comes from the ZIP file. Check it against your program's limit before converting
it to `int` or allocating the output buffer.

An entry with flag bit 0 set is encrypted: refuse it or decrypt it before `readEntry`,
which would call it damaged. For a ZIP64 entry, the sizes are in its extra field.

To write an entry, record method 8, the compressed size (`packed.len`), the plain size and
the `crc32` of the plain bytes in the ZIP metadata.

```nim
import std/[sequtils, strutils, syncio]
import nimDeflate

const MaxPlainSize = 1024'u64 * 1024 # bytes allowed per entry

type Entry = object
  compressionMethod: uint16
  plainSize: uint64
  checksum: uint32

proc readEntry(payload: openArray[byte], entry: Entry): seq[byte] =
  if entry.plainSize > MaxPlainSize:
    raise newException(ValueError, "plain size exceeds the limit")

  case entry.compressionMethod
  of 0:
    if uint64(payload.len) != entry.plainSize:
      raise newException(ValueError, "wrong stored size")
    result = @payload
  of 8:
    result = newSeq[byte](int(entry.plainSize))
    let decoded = inflateRawInto(payload, result)
    if decoded.status != isOk or decoded.written != result.len or
        decoded.used != payload.len:
      raise
        newException(ValueError, "invalid Deflate payload or size: " & $decoded.status)
  else:
    raise newException(ValueError, "unsupported ZIP method")

  if crc32(result) != entry.checksum:
    raise newException(ValueError, "wrong CRC-32")

let plain = @[byte('Z'), byte('I'), byte('P')]
let packed = deflateRaw(plain)
let compressedSize = uint64(packed.len)
let entry =
  Entry(compressionMethod: 8, plainSize: uint64(plain.len), checksum: crc32(plain))
echo "Read ",
  compressedSize, " compressed bytes: ", readEntry(packed, entry).mapIt(char(it)).join

var badChecksum = entry
badChecksum.checksum = entry.checksum xor 1'u32
var tooLarge = entry
tooLarge.plainSize = MaxPlainSize + 1
for invalid in [badChecksum, tooLarge]:
  try:
    discard readEntry(packed, invalid)
  except ValueError as err:
    echo "Refused: ", err.msg
```

It prints:

```text
Read 5 compressed bytes: ZIP
Refused: wrong CRC-32
Refused: plain size exceeds the limit
```

With `status` `isOk`, `readEntry` reports `invalid Deflate payload or size: isOk` when `used`
is less than the payload: bytes follow the stream, so the compressed size is too large. A
compressed size that is too small gives `isTruncated`; a plain size that is too large gives
`isTooShort`, too small `isTooLong`.

## When the local header has zeros

With general-purpose flag bit 3 set, a data descriptor follows the entry data. The local
header's sizes can be zero in this case. Use the central directory's sizes so you pass
only the entry data to the decoder. Your ZIP container code also handles ZIP64 and encryption.
