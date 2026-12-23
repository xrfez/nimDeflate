## Runs the libFuzzer probe against valid streams, every truncation boundary,
## and one-bit variants of each byte.
##
## Seen to fail: with the distance check `d > o` taken out of `inflateCodes`, the probe
## failed with "inflate status differs from reference". Omitting growth for
## literals put the growing output outside bounds.

import utils/[deflatewrite, inflateprobe]

proc main*() =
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
