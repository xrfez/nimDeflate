## Computes the Adler-32 checksum shared by the zlib reader and writer.
## Large inputs accumulate 32 lanes per batch of up to 5,552 bytes.

const
  Base = 65521'u32
  BatchSize = 5552
  Lanes = 32
  ScalarLimit = 256
  ByteWeights = block:
    var weights: array[ScalarLimit, uint16]
    for i in 0 ..< weights.len:
      weights[i] = i.uint16
    weights

type LaneSums = object
  total: array[Lanes, uint16]
  before: array[Lanes, uint32]

func batchSums(data: openArray[byte]): LaneSums {.noinline.} =
  # Lane j sums every 32nd byte. It also sums its totals before each step so
  # the caller can recover the weight of each byte from its distance to the end.
  # The 32-byte steps fit a full AVX2 load. GCC turned the 16-lane form
  # with 32-bit totals into separate scalar accumulators.
  # With 0 <= j < Lanes and 0 <= step < data.len div Lanes, the index
  # step * Lanes + j is at most data.len - 1. Up to 173 steps fit in a
  # batch, so the largest lane total is 44,115 and the largest sum of
  # prior totals is 3,793,890.
  doAssert data.len mod Lanes == 0
  {.push boundChecks: off, overflowChecks: off.}
  for step in 0 ..< data.len div Lanes:
    for j in 0 ..< Lanes:
      result.before[j] += result.total[j].uint32
      result.total[j] += data[step * Lanes + j]
  {.pop.}

func fold(sums: LaneSums): tuple[sum, weighted: uint32] {.inline.} =
  # Each earlier step adds Lanes to a byte's weight. The final step gives
  # lane j weight Lanes - j. The whole batch fits at most 5,536 bytes in
  # lanes, so the sum is at most 1,411,680 and the weighted sum 3,908,236,080.
  for j in 0 ..< Lanes:
    result.sum += sums.total[j].uint32
    result.weighted +=
      Lanes.uint32 * sums.before[j] + (Lanes - j).uint32 * sums.total[j].uint32

func batchedChecksum(data: openArray[byte], previous: uint32): uint32 {.noinline.} =
  var a = previous and 0xFFFF
  var b = previous shr 16
  var i = 0
  while i < data.len:
    # Each starting half is at most 65535. For n <= 5552 bytes this
    # gives b <= 65535 * (n + 1) + 255 * n * (n + 1) / 2 < 2^32.
    let n = min(data.len - i, BatchSize)
    let whole = n - n mod Lanes
    let tail = i + whole
    let stop = i + n
    let (sum, weighted) = fold(batchSums(data.toOpenArray(i, tail - 1)))
    b += whole.uint32 * a + weighted
    a += sum
    for value in data.toOpenArray(tail, stop - 1):
      a += value.uint32
      b += a
    i = stop
    a = a mod Base
    b = b mod Base
  result = (b shl 16) or a

func checksum(
    data: openArray[byte], previous: uint32, continued: static bool
): uint32 {.inline.} =
  var a = previous and 0xFFFF
  var b = previous shr 16
  if data.len < 16:
    for value in data:
      a += value.uint32
      b += a
    # From 1, at most 15 bytes keep a <= 3826 and b <= 30615.
    when continued:
      a = a mod Base
      b = b mod Base
    result = (b shl 16) or a
  elif data.len < ScalarLimit:
    # Fixed weights let the compiler vectorize the byte loop without a
    # per-byte dependency. Its 16-bit products are at most 254 * 255.
    var
      sum = 0'u32
      weighted = 0'u32
    for i, value in data:
      sum += value.uint32
      weighted += (ByteWeights[i] * value.uint16).uint32
    a += sum
    # Each byte at offset i contributes data.len - i times to b.
    b += data.len.uint32 * a - weighted
    when continued:
      # The starting half plus at most 255 bytes is below twice Base.
      if a >= Base:
        a -= Base
    b = b mod Base
    result = (b shl 16) or a
  else:
    result = batchedChecksum(data, previous)

func adler32Whole(data: openArray[byte]): uint32 =
  checksum(data, 1, false)

func adler32Update*(data: openArray[byte], previous: uint32): uint32 =
  ## Extends the checksum of the preceding bytes with `data`. Start at 1.
  checksum(data, previous, true)

func adler32*(data: openArray[byte], previous = 1'u32): uint32 {.inline, raises: [].} =
  ## Returns the Adler-32 that ends a zlib stream (RFC 1950), 1 for empty input. To go on
  ## after earlier bytes, pass their checksum as `previous`: `adler32(b, adler32(a))` is
  ## the checksum of `a` followed by `b`. `deflate` writes it and `inflate` checks it.
  # From the start a short input needs no reduction. The C compiler drops this test
  # where `previous` is left out.
  if previous == 1:
    adler32Whole(data)
  else:
    adler32Update(data, previous)
