## Runs the libFuzzer probe of the writers over fixed inputs at every level:
## selected match lengths, 3 and 258 among them.
##
## Seen to fail: with a match allowed one byte past the end of its block, the probe
## failed with "the growing reader gave isTooLong"; with each match distance one
## too large, with "the growing reader gave isBadDistance".

import utils/deflateprobe

proc shape(distance, length: int): byte =
  # indexes into the tables of `expand`
  byte(distance * 16 + length)

proc main*() =
  ## Nothing and one byte, runs, repeats at near and far distances, and block borders.
  let text = "the cat sat on the mat, the cat sat"
  var varied = newSeq[byte](256)
  for i, b in varied.mpairs:
    b = byte(i)

  var inputs: seq[(byte, seq[byte])] = @[
    (0'u8, @[]),
    (0'u8, @[0'u8]),
    (0'u8, @[255'u8]),
    (0'u8, @(text.toOpenArrayByte(0, text.high))),
    (0'u8, varied),
    (shape(0, 4), @[7'u8]), # a run shorter than any match but one
    (shape(0, 7), @[7'u8]), # a literal and one longest match, and a byte over
    (shape(0, 11), @[0'u8]), # one full block
    (shape(0, 12), @[0'u8]), # one byte into the second block
    (shape(0, 14), @[0'u8]), # matches up to and over a border
    (shape(2, 15), @[1'u8, 2, 3]),
    (shape(6, 8), varied[0 ..< 17]),
    (shape(8, 8), varied),
    (shape(11, 9), @[]),
    (shape(12, 9), @[]), # distance 32767
    (shape(13, 9), @[]), # distance 32768, the window
    (shape(14, 9), @[]), # distance 32769, out of reach
    (shape(13, 14), @[]), # the window across blocks
    (shape(15, 14), @[]), # noise: stored blocks
    (shape(7, 13), varied),
  ]
  for level in 0 .. 9:
    for (form, rest) in inputs:
      probeDeflate(@[byte(level), form] & rest)
  probeDeflate([])
  probeDeflate([13'u8])

when isMainModule:
  main()
