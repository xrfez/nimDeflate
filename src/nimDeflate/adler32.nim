## Computes the Adler-32 checksum shared by the zlib reader and writer.

const
  Base = 65521'u32
  BatchSize = 5552
  BlockSize = 16

func blockSums(data: openArray[byte]): tuple[sum, weighted: uint16] {.noinline.} =
  # An out-of-line loop lets the C compiler vectorize the two reductions.
  # For 16 bytes the largest sums are 4080 and 34680, respectively.
  var weight = BlockSize.uint16
  for value in data:
    result.sum += value.uint16
    result.weighted += weight * value.uint16
    weight -= 1

func checksum(
    data: openArray[byte], previous: uint32, continued: static bool
): uint32 {.inline.} =
  var a = previous and 0xFFFF
  var b = previous shr 16
  if data.len < BlockSize:
    for value in data:
      a += value.uint32
      b += a
    # From 1, at most 15 bytes keep a <= 3826 and b <= 30615.
    when continued:
      a = a mod Base
      b = b mod Base
  else:
    var i = 0
    while i < data.len:
      # Both sums start at most 65520. After n <= 5552 bytes, a <= 1481280
      # and b <= 65520 * (n + 1) + 255 * n * (n + 1) / 2 <= 4294690200.
      let stop = i + min(data.len - i, BatchSize)
      {.push overflowChecks: off.}
      while i <= stop - BlockSize:
        let (sum, weighted) = blockSums(data.toOpenArray(i, i + BlockSize - 1))
        # Each new prefix sum includes the previous a and all bytes up to it.
        b += BlockSize.uint32 * a + weighted.uint32
        a += sum.uint32
        i += BlockSize
      for value in data.toOpenArray(i, stop - 1):
        a += value.uint32
        b += a
      {.pop.}
      i = stop
      a = a mod Base
      b = b mod Base
  result = (b shl 16) or a

func adler32*(data: openArray[byte]): uint32 =
  ## The Adler-32 checksum of `data` (RFC 1950).
  checksum(data, 1, false)

func adler32Update*(data: openArray[byte], previous: uint32): uint32 =
  ## Extends the checksum of the preceding bytes with `data`. Start at 1.
  checksum(data, previous, true)
