## Computes the Adler-32 checksum shared by the zlib reader and writer.

const
  Base = 65521'u32
  BatchSize = 5552
  BlockSize = 16
  BlocksFrom = 32
    ## Shorter inputs are quicker byte by byte than as one block and a tail.

func blockSums(data: openArray[byte]): tuple[sum, weighted: uint16] {.noinline.} =
  # An out-of-line loop lets the C compiler vectorize the two reductions.
  # For 16 bytes the largest sums are 4080 and 34680, respectively.
  var weight = BlockSize.uint16
  for value in data:
    result.sum += value.uint16
    result.weighted += weight * value.uint16
    weight -= 1

func adler32*(data: openArray[byte]): uint32 =
  ## The Adler-32 checksum of `data` (RFC 1950).
  var a = 1'u32
  var b = 0'u32
  if data.len < BlocksFrom:
    # At most 31 bytes from the initial state keep a <= 7906, under Base, but
    # b <= 126511, which is not.
    for value in data:
      a += value.uint32
      b += a
    b = b mod Base
  else:
    var i = 0
    while i < data.len:
      # Both sums start at most 65520. After n <= 5552 bytes, a <= 1481280
      # and b <= 65520 * (n + 1) + 255 * n * (n + 1) / 2 <= 4294690200.
      let stop = i + min(data.len - i, BatchSize)
      # The push covers the indexes, which stay under stop. Without it the
      # compiler no longer sees a 16-byte block, and the checksum takes about
      # twice the instructions (128 bytes: 955 against 498; 1 MiB: 7.22M
      # against 3.42M).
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
