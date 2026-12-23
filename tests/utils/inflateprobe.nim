import std/assertions
import nimDeflate/inflate
from inflateref import nil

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

proc probeInflate*(input: openArray[byte]) =
  ## The first two bytes set the output size (little-endian, capped at 4095).
  ## Both readers decode the remaining bytes into independent buffers.
  if input.len < 2:
    compare([], 0, false)
    compare([], 0, true)
  else:
    let size = int(input[0]) or ((int(input[1]) and 0x0F) shl 8)
    let last = input.high
    compare(input.toOpenArray(2, last), size, false)
    compare(input.toOpenArray(2, last), size, true)
