## Compresses what a byte input describes and reads it back with every reader.
import std/assertions
import nimDeflate/[deflate, inflate]

const
  Distances =
    [1, 2, 3, 4, 5, 8, 17, 258, 259, 1000, 4096, 16385, 32767, 32768, 32769, 65535]
  Lengths = [
    0, 1, 2, 3, 4, 258, 259, 260, 1000, 33000, 65534, 65535, 65536, 66000, 131071,
    140000,
  ]
  StoredBlock = 65535 ## the most bytes one stored block holds
  BlockTokens = 16383 ## the token budget at levels 1 through 9

proc expand*(shape: byte, rest: openArray[byte]): seq[byte] =
  ## `rest` itself when the low nibble of `shape` is 0. Otherwise the low nibble
  ## picks a length, and the high nibble the distance at which the bytes repeat
  ## up to it. A `rest` shorter than the distance is first filled with noise, so
  ## that the only long match is that far back.
  let length = Lengths[shape and 15]
  result = @rest
  if length != 0:
    let distance = Distances[shape shr 4]
    var noise = 0x2545F491'u32
    while result.len < distance:
      noise = noise xor (noise shl 13)
      noise = noise xor (noise shr 17)
      noise = noise xor (noise shl 5)
      result.add byte(noise shr 24)
    for i in result.len ..< length:
      result.add result[i - distance]
    result.setLen(length)

proc checkFixed(stream, data: openArray[byte], wrapped: bool) =
  # One byte less than the data, the exact size, and one more.
  for size in max(0, data.len - 1) .. data.len + 1:
    var dst = newSeq[byte](size)
    let got =
      if wrapped:
        inflateInto(stream, dst)
      else:
        inflateRawInto(stream, dst)
    if size < data.len:
      doAssert got.status == isTooLong, "a short buffer gave " & $got.status
      doAssert got.written <= size, "wrote past a short buffer"
    else:
      let expected = if size == data.len: isOk else: isTooShort
      doAssert got.status == expected, "a fixed buffer gave " & $got.status
      doAssert got.written == data.len, "fixed buffer: output count differs"
      doAssert got.used == stream.len, "fixed buffer: input left over"
    # An empty seq has no storage to take a view of.
    if got.written > 0:
      doAssert dst.toOpenArray(0, got.written - 1) ==
        data.toOpenArray(0, got.written - 1), "fixed buffer: bytes differ"

proc checkRead(stream, data: openArray[byte], wrapped: bool) =
  let got =
    if wrapped:
      inflate(stream, data.len)
    else:
      inflateRaw(stream, data.len)
  doAssert got.status == isOk, "the growing reader gave " & $got.status
  doAssert got.data == data, "the growing reader: bytes differ"
  doAssert got.used == stream.len, "the growing reader: input left over"
  checkFixed(stream, data, wrapped)

proc checkAppend[D: string | seq[byte]](
    prefix: D, data, stream: openArray[byte], level: range[0 .. 9], wrapped: bool
) =
  var dst = prefix
  if wrapped:
    addDeflate(dst, data, level)
  else:
    addDeflateRaw(dst, data, level)
  doAssert dst.len == prefix.len + stream.len, "appending: length differs"
  for i in 0 ..< prefix.len:
    doAssert dst[i] == prefix[i], "appending changed what was there"
  for i, b in stream:
    doAssert byte(dst[prefix.len + i]) == b, "appending: bytes differ"

proc checkLevel*(data: openArray[byte], level: range[0 .. 9]) =
  ## Every writer on `data` at `level`, and every reader on what it wrote.
  let blockBytes = if level == 0: StoredBlock else: BlockTokens
  let blocks = max(1, (data.len + blockBytes - 1) div blockBytes)
  for wrapped in [false, true]:
    let stream =
      if wrapped:
        deflate(data, level)
      else:
        deflateRaw(data, level)
    # A stored block costs 5 bytes, the zlib header and checksum 6.
    let storing = data.len + 5 * blocks + (if wrapped: 6 else: 0)
    doAssert stream.len <= storing, "output longer than storing"
    checkRead(stream, data, wrapped)
    # `deflate` and `deflateRaw` are the case of an empty seq.
    checkAppend("", data, stream, level, wrapped)
    checkAppend("before", data, stream, level, wrapped)
    checkAppend(@[1'u8, 2, 3], data, stream, level, wrapped)

proc probeDeflate*(input: openArray[byte]) =
  ## The first byte is the level (mod 10), the second the shape `expand` gives
  ## to the remaining bytes. Missing bytes count as zero.
  let level =
    if input.len > 0:
      int(input[0]) mod 10
    else:
      0
  let shape =
    if input.len > 1:
      input[1]
    else:
      0'u8
  let rest =
    if input.len > 2:
      @(input.toOpenArray(2, input.high))
    else:
      @[]
  checkLevel(expand(shape, rest), level)
