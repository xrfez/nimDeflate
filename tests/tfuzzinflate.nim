## Runs the libFuzzer probe against valid streams, every truncation boundary,
## and one-bit variants of each byte.
##
## Seen to fail: with the distance check `d > o` taken out of `inflateCodes`, the probe
## failed with "inflate status differs from reference". Omitting growth for
## literals put the growing output outside bounds.
##
## removed CRC comparison (src/nimDeflate/gunzip.nim, `trailer`): "gzip status isOk and
## isOk, not isBadChecksum"
## removed length comparison (src/nimDeflate/gunzip.nim, `trailer`): "gzip status isOk
## and isOk, not isBadChecksum"
## removed distance check (src/nimDeflate/inflate.nim, `inflateCodes`, `o - start` made
## `o`): "fixed form reached into the first member: isOk"
## removed distance check (src/nimDeflate/private/inflatekernel.nim, `op - start` made
## `op`): "fixed form reached into the first member: isBadChecksum"
## removed `twice.len > 0` (tests/utils/inflateprobe.nim): RangeDefect, "value out of
## range: -1"
## removed `written == 0` (tests/utils/inflateref.nim, `inflateInto`): fuzz build
## "applying zero offset to null pointer"

import std/[assertions, sequtils]
import nimDeflate/[inflate, gunzip]
import utils/[deflatewrite, inflateprobe]

proc checkNoHistory(tail: int) =
  ## A second member whose first token reaches back into the first member's bytes,
  ## followed by `tail` literals.
  let data = @[byte('a'), byte('b'), byte('c')]
  var w = BitWriter()
  w.putFixed(@[Token(value: 3, dist: 3)] & repeat(Token(value: ord('d')), tail), true)
  let header = @[0x1f'u8, 0x8b, 8, 0, 0, 0, 0, 0, 0, 255]
  # CRC-32 and length of "abc". Fits the second member only when `tail` is 0.
  let trailer = @[0xc2'u8, 0x41, 0x24, 0x35, 3, 0, 0, 0]
  let file = header & deflateFixed(data) & trailer & header & w.finish() & trailer
  var dst = newSeq[byte](6 + tail)
  let fixed = gunzipInto(file, dst)
  let grown = gunzip(file, 6 + tail)
  doAssert fixed.status == isBadDistance and fixed.written == 3,
    "fixed form reached into the first member: " & $fixed.status
  doAssert grown.status == isBadDistance and grown.data == data,
    "growing form reached into the first member: " & $grown.status

proc main*() =
  # Few bytes stay in the careful loop; many reach the fast one.
  for tail in [0, 600]:
    checkNoHistory(tail)
  # Nothing written into an empty destination. An ordinary build does not fault;
  # `nim asan` guards it: without the guard it reports "applying zero offset to null
  # pointer". Seen to fail with `written == 0` taken out of utils/inflateref.
  probeInflate(
    @[
      0x00'u8, 0x00, 0x58, 0x09, 0x03, 0xb4, 0xfa, 0x68, 0x08, 0x00, 0x10, 0x62, 0x00,
      0x60, 0x00, 0x00, 0x62, 0x00, 0x62, 0x00,
    ]
  )
  probeInflate(@[0'u8, 0] & deflateFixed(@[]))
  let data = @[byte('a'), byte('b'), byte('c')]
  let blocks = [deflateStored(data), deflateFixed(data), deflateDynamic(data)]
  for raw in blocks:
    for stream in [raw, zlibWrap(raw, data)]:
      for size in [0, data.len - 1, data.len, data.len + 1, 4095]:
        var input = @[size.byte, (size shr 8).byte] & stream
        probeInflate(input)
        for cut in 0 ..< input.len:
          probeInflate(input.toOpenArray(0, cut - 1))
        for i in 0 ..< input.len:
          for bit in 0 .. 7:
            let mask = 1'u8 shl bit
            input[i] = input[i] xor mask
            probeInflate(input)
            input[i] = input[i] xor mask

when isMainModule:
  main()
