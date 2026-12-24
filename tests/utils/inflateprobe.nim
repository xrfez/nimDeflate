import std/assertions
import nimDeflate/[inflate, gunzip]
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

proc probeInflate*(input: openArray[byte]) =
  ## The first two bytes set the output size (little-endian, capped at 4095).
  ## Compare raw and zlib with the reference, and both gzip forms with each other.
  if input.len < 2:
    compare([], 0, false)
    compare([], 0, true)
    compareGzip([], 0)
  else:
    let size = int(input[0]) or ((int(input[1]) and 0x0F) shl 8)
    let last = input.high
    compare(input.toOpenArray(2, last), size, false)
    compare(input.toOpenArray(2, last), size, true)
    compareGzip(input.toOpenArray(2, last), size)
