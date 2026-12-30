## Runs alone: checks the cost of growing across 4001 members.
## Calls failed to compile before the gzip readers were exported. Removing the
## header, trailer, member or padding checks changed the status or byte counts.
## Trimming after every member failed the five-second bound.
## The CRC and block tests failed to compile without crc32 and decodeBlocks.
## Changing table 15's zero entry changed a split CRC. Using the word at
## byte 4 twice changed the 16-byte CRC. Removing the full-block or tail
## length checks made the nine-byte CRC read beyond the input.
## Allowing a distance into the preceding output in either loop accepted a match
## at the start of a new stream. Trimming per stream discarded spare room.
## Writing consecutive members failed to compile before addGzip was exported.

import std/[assertions, monotimes, sequtils, strutils, times]
import nimDeflate
from utils/inflateprobe import probeInflate
from nimDeflate/crc32 import crc32, crc32Update
from nimDeflate/inflate import decodeBlocks

func bitCrc(data: openArray[byte], checksum = 0'u32): uint32 =
  result = not checksum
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
  var data: array[4098, byte]
  var random = 0x4f3e792b'u32
  for value in data.mitems:
    random = random xor (random shl 13)
    random = random xor (random shr 17)
    random = random xor (random shl 5)
    value = byte(random and 255)
  const Seed = 0xef036db2'u32
  for n in 0 .. 300:
    doAssert crc32(data.toOpenArray(1, n)) == bitCrc(data.toOpenArray(1, n)),
      "CRC length " & $n
    doAssert crc32Update(data.toOpenArray(1, n), Seed) ==
      bitCrc(data.toOpenArray(1, n), Seed), "seeded CRC length " & $n
  for n in [0, 1, 7, 8, 9, 15, 16, 17, 23, 24, 25, 31, 32, 33, 63, 64, 65, 299, 300]:
    let expected = bitCrc(data.toOpenArray(1, n), Seed)
    for cut in 0 .. n:
      let checksum = crc32Update(data.toOpenArray(1, cut), Seed)
      doAssert crc32Update(data.toOpenArray(cut + 1, n), checksum) == expected,
        "split CRC length " & $n & " at " & $cut
  for n in [999, 1000, 1001, 4095, 4096, 4097]:
    doAssert crc32(data.toOpenArray(1, n)) == bitCrc(data.toOpenArray(1, n)),
      "CRC length " & $n

block crcTableEntries:
  # An all-ones checksum starts with a zero remainder, so one nonzero byte
  # isolates the entry for its value and position in the block.
  var data: array[32, byte]
  for n in [8, 16, 32]:
    for i in 0 ..< n:
      for value in 0 .. 255:
        data[i] = byte(value)
        doAssert crc32Update(data.toOpenArray(0, n - 1), uint32.high) ==
          bitCrc(data.toOpenArray(0, n - 1), uint32.high),
          "CRC table for length " & $n & ", byte " & $i & ", value " & $value
      data[i] = 0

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

func bytes(hex: string): seq[byte] =
  result = @[]
  for c in parseHexStr(hex):
    result.add byte(c)

const
  A = bytes("1f8b08000000000000ff4b4c4a0600c241243503000000")
  B = bytes("1f8b08000000000000ff4b494d030061e1c40c03000000")
  E = bytes("1f8b08000000000000ff03000000000000000000")
  Abc = @[byte('a'), byte('b'), byte('c')]
  Both = Abc & @[byte('d'), byte('e'), byte('f')]

proc check(
    src: openArray[byte], status: InflateStatus, data: seq[byte], used: int, limit = -1
) {.raises: [].} =
  let size = if limit < 0: data.len else: limit
  let grown = gunzip(src, size)
  let label = "input " & $src.len & " expected " & $status & " got "
  doAssert grown.status == status, label & $grown.status
  doAssert grown.used == used, "used " & $grown.used & " expected " & $used
  doAssert grown.data == data, "growing bytes"
  var buf = newSeqWith(size + 2, 0xa5'u8)
  let fixed = gunzipInto(src, buf.toOpenArray(1, size))
  let expected =
    if size > data.len and status in {isOk, isTrailing}: isTooShort else: status
  doAssert fixed.status == expected,
    "fixed expected " & $expected & " got " & $fixed.status
  doAssert fixed.used == used and fixed.written == data.len, "fixed counts"
  doAssert buf[1 .. data.len] == data, "fixed bytes"
  doAssert buf[0] == 0xa5 and buf[^1] == 0xa5, "buffer overrun"

block members:
  check(A, isOk, Abc, 23)
  check(A & @[0'u8], isOk, Abc, 24)
  check(A & @[1'u8], isTrailing, Abc, 23)
  check(A & B, isOk, Both, 46)
  check(E, isOk, @[], 20)
  check(E & A, isOk, Abc, 43)
  check(A & E, isOk, Abc, 43)
  check(A & E & B, isOk, Both, 66)
  check(A & B, isTooLong, Abc, 35)
  check(A & B, isOk, Both, 46, 7)
  check(A & bytes("0000000000"), isOk, Abc, 28)
  check(A & bytes("0000"), isOk, Abc, 25, 4)
  for tail in [
    bytes("4a554e4b"),
    bytes("00004a"),
    bytes("0000000000") & B,
    bytes("1f00"),
    bytes("008b"),
  ]:
    check(A & tail, isTrailing, Abc, 23)
    check(A & tail, isTrailing, Abc, 23, 4)
  for tail in [bytes("1f"), bytes("1f8b")]:
    check(A & tail, isTruncated, Abc, 23)

block appendedMembers:
  let suffix = [byte('d'), byte('e'), byte('f')]
  var buf: seq[byte] = @[]
  addGzip(buf, Abc)
  addGzip(buf, suffix, level = 0)
  check(buf, isOk, Both, buf.len)

  var text = ""
  addGzip(text, Abc)
  addGzip(text, suffix, level = 0)
  check(text.toOpenArrayByte(0, text.high), isOk, Both, text.len)

block cuts:
  let stream = A & B
  for cut in 0 .. stream.len:
    let base = if cut > A.len: A.len else: 0
    let n = cut - base
    let count = (if base > 0: 3 else: 0) + clamp(n - 11, 0, 3)
    let status =
      if n == 23:
        isOk
      elif n < 15:
        isTruncated
      else:
        isNoChecksum
    let used =
      if n < 10:
        base
      elif n in 15 .. 22:
        base + 15
      else:
        cut
    check(stream.toOpenArray(0, cut - 1), status, Both[0 ..< count], used, 6)

block trailers:
  for i in 15 .. 22:
    var aBad = A
    var bBad = B
    aBad[i] =
      if i == 19:
        4'u8
      else:
        aBad[i] xor 1
    bBad[i] =
      if i == 19:
        4'u8
      else:
        bBad[i] xor 1
    check(aBad, isBadChecksum, Abc, 15)
    check(A & bBad, isBadChecksum, Both, 38, 7)
  var badEmpty = E
  badEmpty[12] = 1
  check(badEmpty, isBadChecksum, @[], 12)

block headers:
  for prefix in ["00", "1f00", "1f8b07", "1f8b0820", "1f8b0840", "1f8b0880"]:
    let short = bytes(prefix)
    check(short, isBadHeader, @[], 0)
    check(short & A[short.len .. ^1], isBadHeader, @[], 0)
  var bad = B
  bad[2] = 7
  check(A & bad, isBadHeader, Abc, 23)
  let body = A[10 .. ^1]
  check(bytes("1f8b0801fffffffffe00") & body, isOk, Abc, 23)
  check(bytes("1f8b08020000000000ff90c9") & body, isOk, Abc, 25)
  check(bytes("1f8b08020000000000ff3412") & body, isBadHeader, @[], 0)
  let fields = bytes("1f8b081e0000000000ff0100586e0063003b09")
  check(fields & body, isOk, Abc, 32)
  check(B & fields & body, isOk, Both[3 .. ^1] & Abc, 55)
  for n in 0 ..< fields.len:
    check(fields.toOpenArray(0, n - 1), isTruncated, @[], 0)
  check(bytes("1f8b08040000000000ff0000") & body, isOk, Abc, 25)
  check(bytes("1f8b08040000000000ff0001") & newSeq[byte](256) & body, isOk, Abc, 281)
  check(bytes("1f8b08040000000000ffffff") & body, isTruncated, @[], 0)
  for flag in [8'u8, 16]:
    var header = A[0 .. 9]
    header[3] = flag
    check(header & bytes("00") & body, isOk, Abc, 24)
    check(A & header & bytes("656e64"), isTruncated, Abc, 23)

block blocks:
  let header = A[0 .. 9]
  check(A & header & @[7'u8], isBadBlockType, Abc, 34)
  check(header & bytes("0101000000"), isBadStored, @[], 15)
  let match = bytes("1f8b08000000000000ff032200c241243503000000")
  check(A & match, isBadDistance, Abc, 35)
  # The same match followed by 300 literal zeros in a fixed block. Its trailer
  # would be correct if a distance into the previous member were allowed.
  let long =
    A & header & bytes("0322") & repeat(6'u8, 300) & bytes("0001e7fd062f010000")
  check(long, isBadDistance, Abc, 35, 300)
  doAssert gunzip(long, 300, 300).status == isBadDistance
  let stored = A & header & bytes("010300fcff64656661e1c40c03000000")
  check(stored, isOk, Both, stored.len)
  let part = gunzip(stored, 5)
  doAssert part.status == isTooLong and part.data == Both[0 ..< 5] and part.used == 40
  var dst: array[5, byte]
  let fixed = gunzipInto(stored, dst)
  doAssert fixed.status == isTooLong and fixed.written == 3 and fixed.used == 38
  doAssert dst[0 .. 2] == Abc

proc checkHints(src: openArray[byte], limit: int) =
  let expected = gunzip(src, limit)
  let n = expected.data.len
  for hint in [0, -1, int.low, n div 2, n, n + 1, 3 * n + 1, int.high]:
    let got = gunzip(src, limit, sizeHint = hint)
    doAssert got == expected, "hint changed status, data or used"
    doAssert got.data.capacity <= 2 * n, "kept oversized buffer"
    if hint <= 0:
      doAssert got.data.capacity == expected.data.capacity,
        "nonpositive hint changed growth"

block manyMembers:
  # One dynamic block expanding to four MiB of zeros, then 4000 one-byte members.
  const Size = 4 shl 20
  var src = bytes("1f8b0800000000000003edc101010000008220ffaf6e484001")
  src.setLen(4088)
  src.add bytes("7c1b6a40471100004000")
  let full = gunzip(src, int.high, int.high)
  doAssert full.ok and full.data.len == Size
  when not defined(gcRefc): # refc rounds a capacity its own way
    doAssert full.data.capacity == src.len * 1032
  doAssert gunzip(src, int.high, Size - 1).data.capacity <= src.len * 1032
  checkHints(src, 4097)
  let one = bytes("1f8b08000000000000036300008def02d201000000")
  for i in 0 ..< 4000:
    src.add one
  let start = getMonoTime()
  let grown = gunzip(src, 6 shl 20)
  doAssert (getMonoTime() - start).inMilliseconds < 5000, "trimmed per member"
  var dst = newSeq[byte](Size + 4000)
  let fixed = gunzipInto(src, dst)
  doAssert fixed.ok and fixed.written == dst.len and fixed.used == src.len
  doAssert grown.ok and grown.used == src.len and grown.data == dst
  doAssert dst == newSeq[byte](dst.len)

block hints:
  for limit in [int.low, -1, 0, 1, 3, 5, 6, 10, int.high]:
    for src in [@[], E, A & B, A & B[0 .. 13], A & B[0 .. 17], A & @[1'u8]]:
      checkHints(src, limit)
    let r = gunzip(A & B, limit)
    doAssert r.data == Both[0 ..< clamp(limit, 0, 6)]
    doAssert r.status == (if limit < 6: isTooLong else: isOk)
  doAssert gunzip(E, int.low, int.high).ok
  when not defined(gcRefc): # refc rounds a capacity its own way
    doAssert gunzip(A & B, 100, 7).data.capacity == 7, "ignored hint"
  doAssert gunzip(A & B, 6, 9).data.capacity == 6, "hint exceeded limit"
  doAssert gunzip(A & B, 6, 5).data.capacity == 6, "growth exceeded limit"

block probe:
  for size in [0'u8, 3, 6, 7]:
    for stream in [E, A & B, A & B[0 .. 13], A & @[1'u8]]:
      probeInflate(@[size, 0] & stream)
