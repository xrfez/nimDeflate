## The CRC and block tests failed to compile without crc32 and decodeBlocks.
## Allowing a distance into the preceding output in either loop accepted a match
## at the start of a new stream. Trimming per stream discarded spare room.

import std/assertions
import nimDeflate
from nimDeflate/crc32 import crc32
from nimDeflate/inflate import decodeBlocks

func bitCrc(data: openArray[byte]): uint32 =
  result = uint32.high
  for b in data:
    result = result xor b.uint32
    for _ in 0 ..< 8:
      let low = result and 1
      result = result shr 1
      if low != 0:
        result = result xor 0xedb88320'u32
  result = not result

block crc:
  const Digits = "123456789"
  doAssert crc32(Digits.toOpenArrayByte(0, Digits.high)) == 0xcbf43926'u32
  var data: array[18, byte]
  for i in 0 .. data.high:
    data[i] = byte((i * 197) and 255)
  for n in 0 .. 17:
    doAssert crc32(data.toOpenArray(1, n)) == bitCrc(data.toOpenArray(1, n)),
      "CRC length " & $n

block independentBlocks:
  var dst = newSeq[byte](300)
  let empty = decodeBlocks([3'u8, 0], dst, dst.len, 3)
  doAssert empty.ok and empty.written == 3 and dst.len == 300, "lost spare room"
  for n in [3, 20]:
    var src = @[3'u8, 0x22, 0]
    src.setLen(n)
    let decoded = decodeBlocks(src, dst, dst.len, 3)
    doAssert decoded.status == isBadDistance, "distance accepted at length " & $n
    doAssert decoded.written == 3 and decoded.used == 2
