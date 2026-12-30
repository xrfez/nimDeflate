# Read and write one ZIP entry

For whole ZIP archives, use [zippy's `ziparchives`](https://github.com/guzba/zippy).
nimDeflate handles the compressed bytes of an entry. Your container code handles the archive.

## Read and write the entry data

Take the compression method, compressed size, plain size and CRC-32 from the central
directory. Pass exactly the compressed size in bytes from the entry's payload to the
reader below. Method 8 uses raw Deflate. Method 0 stores the bytes as-is, so reading it is
a copy. The plain size comes from the ZIP file. Check it against your program's limit
before converting it to `int` or allocating the output buffer.

The example writes an entry in memory with `deflateRaw`. Record its compressed and plain
sizes and the `crc32` of the plain bytes when writing the ZIP metadata.

```nim
import std/[assertions, syncio]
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
      raise newException(ValueError, "invalid Deflate payload or size")
  else:
    raise newException(ValueError, "unsupported ZIP method")

  if crc32(result) != entry.checksum:
    raise newException(ValueError, "wrong CRC-32")

proc refusal(payload: openArray[byte], entry: Entry): string =
  try:
    discard readEntry(payload, entry)
  except ValueError as err:
    result = err.msg

let plain = @[byte('Z'), byte('I'), byte('P')]
let packed = deflateRaw(plain)
let compressedSize = uint64(packed.len)
let entry =
  Entry(compressionMethod: 8, plainSize: uint64(plain.len), checksum: crc32(plain))
doAssert readEntry(packed, entry) == plain
echo "Deflated entry verified (", compressedSize, " compressed bytes)"

var stored = entry
stored.compressionMethod = 0
doAssert readEntry(plain, stored) == plain

# The refusal checks catch a missing size, method, or CRC check.
doAssert refusal(@[], stored) == "wrong stored size"
doAssert refusal(@[], entry) == "invalid Deflate payload or size"
doAssert refusal(packed & @[0'u8], entry) == "invalid Deflate payload or size"
var changed = entry
changed.compressionMethod = 99
doAssert refusal(packed, changed) == "unsupported ZIP method"
changed = entry
changed.checksum = entry.checksum xor 1'u32
let badCrc = refusal(packed, changed)
doAssert badCrc == "wrong CRC-32"
echo "Refused: ", badCrc
changed = entry
changed.plainSize = MaxPlainSize + 1
let tooLarge = refusal(packed, changed)
doAssert tooLarge == "plain size exceeds the limit"
echo "Refused: ", tooLarge
```

## When the local header has zeros

With general-purpose flag bit 3 set, a data descriptor follows the entry data. The local
header's sizes can be zero in this case. Use the central directory's sizes so you pass
only the entry data to the decoder. Your ZIP container code also handles ZIP64 and encryption.
