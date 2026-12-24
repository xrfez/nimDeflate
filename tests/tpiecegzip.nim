## Checks streaming gzip against the whole-buffer decoder across buffer cuts.
## removed `s.blocks.resetMember()` (src/nimDeflate/pieces.nim): "split magic lost
## the next member".
## removed `s.gzip = nextGzipMember()` (src/nimDeflate/pieces.nim): "split magic
## lost the next member".
## added `s.total = 0` to `resetMember` (src/nimDeflate/pieceblocks.nim): "split
## magic lost the next member".
## removed the `final` test after a member (src/nimDeflate/pieces.nim,
## `feedGzipEnd`): "valid first member must wait for final".
## removed `isTruncated` for a lone 1F, giving `isTrailing`
## (src/nimDeflate/pieces.nim): "tail @[31]: got isTrailing, expected isTruncated".
## removed magic and method check (src/nimDeflate/piecegzip.nim): "first magic:
## got isTooLong".
## removed reserved flag check (src/nimDeflate/piecegzip.nim): "reserved flag 5:
## got isTooLong".
## removed header CRC comparison (src/nimDeflate/piecegzip.nim): "header CRC: got
## isTooLong".
## removed the extra field phase (src/nimDeflate/piecegzip.nim, `nextField`):
## "optional flags 4: got isBadChecksum".
## removed the wait for a whole extra field (src/nimDeflate/piecegzip.nim):
## "optional flags 4: got isBadTable".
## removed the wait for a whole name or comment (src/nimDeflate/piecegzip.nim):
## "optional flags 8: got isBadBlockType".
## removed trailer comparison (src/nimDeflate/piecegzip.nim): "data CRC: got isOk".
## removed `r.status != isOk` (src/nimDeflate/pieces.nim, `feedBlocks`): "single
## member: got isBadChecksum".
## removed nonzero padding check (src/nimDeflate/pieces.nim): "padding then a
## member is trailing data".
## removed `pos < src.len` around the source slice (src/nimDeflate/pieces.nim,
## `feedBlocks`): under UBSan, "applying zero offset to null pointer".

import std/[assertions, sequtils, typetraits]
import nimDeflate/[crc32, gunzip, inflate, pieces]
import utils/[deflatewrite, pieceschedules]

const Header = [0x1F'u8, 0x8B, 8, 0, 0, 0, 0, 0, 0, 255]

proc addLittle(dst: var seq[byte], value: uint32, width: int) =
  for i in 0 ..< width:
    dst.add ((value shr (i * 8)) and 255).byte

proc member(
    raw, data: openArray[byte], flags = 0'u8, extraLen = 3, textLen = 3
): seq[byte] =
  result = @Header
  result[3] = flags
  if (flags and 4) != 0:
    result.addLittle(extraLen.uint32, 2)
    result.add repeat(0xD5'u8, extraLen)
  if (flags and 8) != 0:
    result.add repeat(byte('n'), textLen)
    result.add 0
  if (flags and 16) != 0:
    result.add repeat(byte('c'), textLen)
    result.add 0
  if (flags and 2) != 0:
    result.addLittle(crc32(result), 2)
  result.add raw
  result.addLittle(crc32(data), 4)
  result.addLittle(data.len.uint32, 4)

proc expected(src: openArray[byte], limit: int): Inflated =
  gunzip(src, limit)

proc check(
    src: openArray[byte],
    limit: int,
    want: Inflated,
    cuts: Cuts,
    name: string,
    dst: var seq[byte],
    late = false,
) =
  var s = initInflater(ifGzip, limit)
  checkSchedule(
    s,
    feed,
    src,
    want,
    cuts,
    name,
    dst,
    late,
    needsFinal = true,
    allowsTrailingLookahead = true,
  )

proc checksumCuts() =
  var data: array[270, byte]
  for i in 0 .. data.high:
    data[i] = byte((i * 197 + 91) and 255)
  let wanted = crc32(data)
  for cut in 0 .. data.len:
    let first = crc32Update(data.toOpenArray(0, cut - 1), 0)
    let got =
      if cut == data.len:
        crc32Update([], first)
      else:
        crc32Update(data.toOpenArray(cut, data.high), first)
    doAssert got == wanted, "continued checksum differs at " & $cut

proc headerCases(a: seq[byte]) =
  let data = [65'u8]
  let raw = deflateFixed(data)
  for flags in [1'u8, 2, 4, 8, 16, 31]:
    everyPair(member(raw, data, flags), 1, "optional flags " & $flags, expected, check)
  everyPair(
    member(raw, data, 30, extraLen = 0, textLen = 0), 1, "empty fields", expected, check
  )
  for (offset, value, name) in [
    (0, 0'u8, "first magic"),
    (1, 0'u8, "second magic"),
    (2, 7'u8, "method"),
    (3, 0x20'u8, "reserved flag 5"),
    (3, 0x40'u8, "reserved flag 6"),
    (3, 0x80'u8, "reserved flag 7"),
  ]:
    var bad = a
    bad[offset] = value
    everyPair(bad, 0, name, expected, check)
    everyPair(bad[0 .. offset], 0, name & " in short header", expected, check)
  var bad = member(raw, data, 2)
  bad[11] = bad[11] xor 1
  everyPair(bad, 0, "header CRC", expected, check)
  everyPair(a & bad, 1, "second header CRC", expected, check)
  let long = member(raw, data, 30, extraLen = 65535, textLen = 40000)
  var dst = newSeq[byte](2)
  check(
    long,
    1,
    expected(long, 1),
    Cuts(firstIn: 1, firstOut: 0, inChunk: 293, outChunk: 1),
    "long header",
    dst,
  )

proc trailerCases(a, b: seq[byte]) =
  var bad = b
  bad[^8] = bad[^8] xor 1
  everyPair(bad, 1, "data CRC", expected, check)
  everyPair(a & bad, 2, "second data CRC", expected, check)
  everyPair(bad[0 .. ^2], 1, "short trailer with wrong CRC", expected, check)
  bad = b
  bad[^1] = 1
  everyPair(bad, 1, "member size", expected, check)
  for tail in [
    @[0'u8, 0, 0],
    @[0'u8, 0, 0x1F] & b[1 .. ^1],
    @[0xDC'u8],
    @[0'u8, 0, 0xDC],
    @[0x1F'u8, 0],
    @[0x1F'u8],
  ]:
    everyPair(a & tail, 1, "tail " & $tail, expected, check)

proc boundaries(a, b: seq[byte]) =
  var s = initInflater(ifGzip, 2)
  var dst: array[2, byte]
  let first = s.feed(a, dst)
  doAssert first.state == fsNeedInput and first.used == a.len,
    "valid first member must wait for final"
  let magic = s.feed([0x1F'u8], dst)
  doAssert magic.state == fsNeedInput and magic.consumed == 1 and magic.used == a.len,
    "split magic must wait for its second byte"
  let last = s.feed(b.toOpenArray(1, b.high), dst, true)
  doAssert last.state == fsDone and last.status == isOk and last.total == 2 and
    last.used == a.len + b.len and dst[0] == 66, "split magic lost the next member"

  s = initInflater(ifGzip, 1)
  let pad = s.feed(a & @[0'u8, 0], dst)
  doAssert pad.state == fsNeedInput and pad.used == a.len and pad.consumed == a.len + 2,
    "padding must wait for final"
  let junk = s.feed(b, dst, true)
  doAssert junk.state == fsDone and junk.status == isTrailing and junk.used == a.len and
    junk.consumed == 0 and junk.total == 1, "padding then a member is trailing data"

proc members(a, b, empty: seq[byte]) =
  everyPair(a, 1, "single member", expected, check)
  everyPair(empty, 0, "empty member", expected, check)
  everyPair(a & b, 2, "two members and cumulative limit", expected, check)
  everyPair(a & empty & b, 2, "three members", expected, check)
  let seed = member(deflateFixed([65'u8, 65, 65]), [65'u8, 65, 65])
  let match = member([3'u8, 0x22, 0], [65'u8, 65, 65])
  everyPair(seed & match, 3, "cross-member distance", expected, check)
  let long = seed & match & repeat(0'u8, 300)
  var dst = newSeq[byte](301)
  check(
    long,
    300,
    expected(long, 300),
    Cuts(firstIn: long.len, firstOut: 300, inChunk: long.len, outChunk: 300),
    "cross-member distance with fast-loop room",
    dst,
  )

proc reusedBuffers(a, b: seq[byte]) =
  var src = a & b
  var dst: array[1, byte]
  var s = initInflater(ifGzip, 2)
  let first = s.feed(src, dst)
  doAssert first.state == fsNeedOutput and first.written == 1 and dst[0] == 65,
    "second member must wait for room"
  for i in 0 ..< first.consumed.int:
    src[i] = 0xFF
  dst[0] = 0xFF
  let last = s.feed(src.toOpenArray(first.consumed.int, src.high), dst, true)
  doAssert last.state == fsDone and last.status == isOk and last.written == 1 and
    last.total == 2 and last.used == src.len and dst[0] == 66,
    "reusing released buffers changed the next member"

proc largeCuts() =
  let data = toSeq(0 ..< 378).mapIt(byte(it mod 13 + 65))
  let tiny = [90'u8]
  for raw in [deflateStored(data), deflateFixed(data), deflateDynamic(data)]:
    let src = member(raw, data, 30) & member(deflateFixed(tiny), tiny, 2) & @[0'u8, 0]
    everyCut(
      src, data.len + tiny.len, "single cuts and final truncations", expected, check
    )

proc emptyBuffers(a: seq[byte]) =
  let src: seq[byte] = @[]
  var dst: seq[byte] = @[]
  for format in InflateFormat:
    var s = initInflater(format, 1)
    doAssert s.feed(src, dst).state == fsNeedInput, "empty seqs must wait for input"
    let r = s.feed(src, dst, true)
    doAssert r.state == fsDone and r.status == isTruncated and r.used == 0,
      "final empty seqs must truncate"
  var s = initInflater(ifGzip, 1)
  let r = s.feed(a, dst, true)
  doAssert r.state == fsNeedOutput and r.written == 0, "empty dst must pause for output"
  var outByte: array[1, byte]
  let full = s.feed(a.toOpenArray(r.consumed.int, a.high), outByte, true)
  doAssert full.state == fsDone and full.status == isOk and outByte[0] == 65,
    "resuming after empty dst lost output"

proc main*() =
  static:
    doAssert supportsCopyMem(Inflater) and sizeof(Inflater) <= 48 * 1024
  let
    a = member(deflateFixed([65'u8]), [65'u8])
    b = member(deflateStored([66'u8]), [66'u8])
    empty = member(deflateFixed([]), [])
  checksumCuts()
  boundaries(a, b)
  emptyBuffers(a)
  members(a, b, empty)
  reusedBuffers(a, b)
  headerCases(a)
  trailerCases(a, b)
  largeCuts()
  echo "Inflater bytes: ", sizeof(Inflater)

when isMainModule:
  main()
