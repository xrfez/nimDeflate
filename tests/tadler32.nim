## Adler-32 checksums across batch boundaries, alignments and continuation splits,
## plus fixed RFC 1950 vectors for the zlib reader and writer.
##
## Without the 5552-byte batch cap, the fixed Adler-32 vector failed. Taking
## any checksum for an empty output failed "wrong checksum of no bytes".
## Raising the batch cap to 5553 failed with "continued Adler-32 batch overflow".
## Skipping the batch tail or weighting each lane one less changed the checksum.
## Removing the kernel's length assertion let a partial step through. Skipping
## normalization in the short continuation loop changed the checksum across a split.

import nimDeflate
import std/[assertions, sequtils]
import nimDeflate/adler32 {.all.}
from nimDeflate/deflate import deflate
import utils/[bytefixtures, deflatewrite]

func adlerStep(previous: uint32, value: byte): uint32 =
  let a = ((previous and 0xFFFF) + value.uint32) mod 65521
  let b = ((previous shr 16) + a) mod 65521
  (b shl 16) or a

proc checkAdler32(data: openArray[byte], kind: string, splits = false) =
  # The fixture writer applies the RFC 1950 recurrence modulo 65521 after each byte.
  var expected = 0'u32
  for value in adlerBytes(data):
    expected = (expected shl 8) or value.uint32
  doAssert adler32(data) == expected,
    "Adler-32 mismatch for " & kind & ", length " & $data.len
  if splits:
    var previous = 1'u32
    for cut in 0 .. data.len:
      doAssert adler32Update(data.toOpenArray(cut, data.high), previous) == expected,
        "continued Adler-32 mismatch for " & kind & ", length " & $data.len & ", cut " &
          $cut
      if cut < data.len:
        previous = adlerStep(previous, data[cut])

proc main*() =
  block adler_partial_step:
    doAssertRaises AssertionDefect:
      discard batchSums([1'u8])
  block adler_batch_limit:
    const Previous = 0xFFF0FFF0'u32
    let data = repeat(0xFF'u8, 5553)
    var expected = Previous
    for value in data:
      expected = adlerStep(expected, value)
    doAssert adler32Update(data, Previous) == expected,
      "continued Adler-32 batch overflow"
  block adler_batches:
    let
      size = 4 * 5552 + 32
      random = randomBytes(size, 741, 256)
      highBytes = repeat(0xFF'u8, size)
      zeros = newSeq[byte](size)
    for (data, kind) in [
      (random, "random"), (highBytes, "all 255"), (zeros, "all zero")
    ]:
      for length in 0 .. 300:
        checkAdler32(data.toOpenArray(1, length), kind, splits = true)
      for batch in 1 .. 4:
        for length in batch * 5552 - 1 .. batch * 5552 + 1:
          checkAdler32(data.toOpenArray(1, length), kind, splits = true)
    for offset in 0 ..< 32:
      # Consecutive offsets cover every alignment of a 32-byte load.
      for length in [287, 288, 289]:
        checkAdler32(
          random.toOpenArray(offset, offset + length - 1), "offset " & $offset
        )
    checkAdler32(repeat(0xFF'u8, 1 shl 20), "all 255")
  block adler:
    # Fixed RFC 1950 checksum vectors, including inputs longer than the 5552-byte batch.
    proc check(data: seq[byte], checksum: array[4, byte]) =
      let z = @[0x78'u8, 0x9C] & deflateStored(data) & @checksum
      var dst = newSeq[byte](data.len)
      doAssert inflateInto(z, dst).ok() and dst == data, "fixed Adler-32 vector"
      let written = deflate(data, 0)
      doAssert written[written.len - 4 .. ^1] == @checksum, "written Adler-32 vector"

    check(bytesOf("Wikipedia"), [0x11'u8, 0xE6, 0x03, 0x98])
    check(@[], [0'u8, 0, 0, 1])
    doAssert inflate(@[0x78'u8, 0x9C] & deflateStored([]) & @[0'u8, 0, 0, 2], 0).status ==
      isBadChecksum, "wrong checksum of no bytes"
    check(repeat(0xFF'u8, 1 shl 20), [0x8E'u8, 0x88, 0xEF, 0x11])
    check(repeat(0xFF'u8, 100_000), [0x14'u8, 0x9A, 0x30, 0x2C])
  echo "tadler32: ok"

when isMainModule:
  main()
