import std/assertions
import nimDeflate/[crc32, inflate, gunzip]
from inflateref import nil

proc checkOutput(
    src: openArray[byte],
    grown: Inflated,
    fixed: InflateResult,
    buffer: openArray[byte],
    wrapped: bool,
) =
  let expected =
    case fixed.status
    of isTooShort:
      if wrapped:
        {isOk, isTrailing}
      else:
        {isOk}
    of isTooLong, isTruncated:
      {isTooLong, isTruncated}
    else:
      {fixed.status}
  doAssert grown.status in expected,
    "growing status " & $grown.status & " against " & $fixed.status
  doAssert grown.data.len in fixed.written .. buffer.len,
    "growing output outside bounds"
  doAssert grown.used in 0 .. src.len, "growing input count outside bounds"
  if fixed.status notin {isTooLong, isTruncated}:
    doAssert grown.data.len == fixed.written and grown.used == fixed.used,
      "growing counts differ from fixed"
  if fixed.written > 0: # an empty sequence has no storage to take a view of
    doAssert grown.data.toOpenArray(0, fixed.written - 1) ==
      buffer.toOpenArray(0, fixed.written - 1), "growing bytes differ from fixed"
  doAssert grown.data.capacity <= 2 * grown.data.len, "growing output holds too much"

proc checkGrowing*(
    src: openArray[byte], fixed: InflateResult, buffer: openArray[byte], wrapped: bool
) =
  ## The growing form on `src`, limited to `buffer.len`, against the `fixed` decode that
  ## filled `buffer`. It may return more only where the fixed form drops a whole match or
  ## stored block, and then it may meet the end of the input before the limit.
  let grown =
    if wrapped:
      inflate(src, buffer.len)
    else:
      inflateRaw(src, buffer.len)
  checkOutput(src, grown, fixed, buffer, wrapped)

proc compareGzip(src: openArray[byte], size: int) =
  var dst = newSeq[byte](size)
  let fixed = gunzipInto(src, dst)
  let grown = gunzip(src, size)
  checkOutput(src, grown, fixed, dst, true)

proc compare(src: openArray[byte], size: int, wrapped: bool) =
  var actual = newSeq[byte](size)
  var expected = newSeq[byte](size)
  for i in 0 ..< size:
    actual[i] = 0xA5
    expected[i] = 0xA5
  let got =
    if wrapped:
      inflateInto(src, actual)
    else:
      inflateRawInto(src, actual)
  let want =
    if wrapped:
      inflateref.inflateInto(src, expected)
    else:
      inflateref.inflateRawInto(src, expected)
  doAssert ord(got.status) == ord(want.status), "inflate status differs from reference"
  doAssert got.used == want.used, "inflate input count differs from reference"
  doAssert got.written == want.written, "inflate output count differs from reference"
  doAssert actual == expected, "inflate destination differs from reference"

  checkGrowing(src, got, actual, wrapped)

proc addLittle32(dst: var seq[byte], value: uint32) =
  for i in 0 .. 3:
    dst.add byte((value shr (8 * i)) and 0xff)

proc gzipMember*(raw, data: openArray[byte]): seq[byte] =
  ## `raw` behind a fixed gzip header, with the CRC-32 and length of `data` after it.
  result = @[0x1f'u8, 0x8b, 8, 0, 0, 0, 0, 0, 0, 255]
  result.add raw
  result.addLittle32(crc32(data))
  result.addLittle32(uint32(data.len))

proc checkFile(file: seq[byte], limit: int, status: InflateStatus, data: seq[byte]) =
  ## Both gzip forms on `file` with room for `limit` bytes: they end with `status`
  ## after `data`, and an `isOk` file is used whole.
  var dst = newSeq[byte](limit)
  let fixed = gunzipInto(file, dst)
  let grown = gunzip(file, limit)
  checkOutput(file, grown, fixed, dst, true)
  doAssert fixed.status == status and grown.status == status,
    "gzip status " & $fixed.status & " and " & $grown.status & ", not " & $status
  doAssert grown.data == data, "gzip bytes differ from the raw stream's"
  if status == isOk:
    doAssert fixed.used == file.len, "gzip input left unused"

proc checkMembers(src: openArray[byte], size, trailerBit: int) =
  ## Random bytes never carry a right CRC-32, so wrap a raw stream that decodes
  ## in gzip members: one, two, two without room, and two with a damaged trailer.
  let plain = inflateRaw(src, size)
  if plain.ok:
    let member = gzipMember(src.toOpenArray(0, plain.used - 1), plain.data)
    let both = member & member
    let twice = plain.data & plain.data
    checkFile(member, plain.data.len, isOk, plain.data)
    checkFile(both, twice.len, isOk, twice)
    if twice.len > 0:
      checkFile(both, twice.len - 1, isTooLong, twice[0 ..< twice.high])
    var damaged = both
    let at = damaged.len - 8 + trailerBit div 8
    damaged[at] = damaged[at] xor (1'u8 shl (trailerBit mod 8))
    checkFile(damaged, twice.len, isBadChecksum, twice)

proc probeStream(src: openArray[byte], size, trailerBit: int) =
  compare(src, size, false)
  compare(src, size, true)
  compareGzip(src, size)
  checkMembers(src, size, trailerBit)

proc probeInflate*(input: openArray[byte]) =
  ## The first two bytes set the output size (little-endian, capped at 4095).
  ## Compare raw and zlib with the reference, and both gzip forms with each other.
  ## A raw stream that fits the size is also read back from gzip members; the last
  ## input byte picks the trailer bit to damage.
  var size = 0
  if input.len >= 2:
    size = int(input[0]) or ((int(input[1]) and 0x0F) shl 8)
  if input.len > 2:
    let trailerBit = int(input[input.high]) and 63
    probeStream(input.toOpenArray(2, input.high), size, trailerBit)
  else:
    probeStream([], size, 0)
