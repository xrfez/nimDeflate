## Counts heap allocations for fixed-buffer and incremental decodes, with byte and
## text input. The expected count is zero. `tnoalloc.nim.cfg` must define
## `nimAllocStats`, or nothing is counted.
## The streams are valid ones (for gzip also two members and an extra field), damaged
## ones (a flipped checksum bit, or for raw Deflate a reserved block type), truncated
## ones (the last byte cut off), ones with a trailing byte, a bad table or a bad
## distance, and valid ones with an output one byte short or one byte long.
## A `newSeq` for the dynamic block code lengths failed the `inflateInto` check.
## A `newSeq` before returning `fsNeedInput` failed the `initInflater/feed` check.
## A `newSeq` at the second gzip member failed the check of the two members, and one
## at `isBadDistance` the check of the bad distance, each for `gunzipInto` or
## `inflateRawInto` and, planted in the decoder in pieces, for `initInflater/feed`.

import std/[assertions, importutils, random]
import nimDeflate
import utils/[deflatewrite, inflatecheck]

const
  Payload = "hello, hello"
  InputSize = 1000
  OutputSize = 700

type Input = object
  # Not `data`, `size` and `expected`: templates below have parameters of those names.
  name: string
  stream: seq[byte]
  room: int # length of the output buffer, and the limit for `feed`
  status: InflateStatus

proc feedInPieces[T: byte | char](
    format: DeflateFormat, src: openArray[T], size: int
): tuple[decoded: FeedResult, states: set[FeedState]] =
  var reader = initInflater(format, size)
  var dst: array[OutputSize, byte]
  var pos = 0
  var limit = min(InputSize, src.len)
  while true:
    result.decoded =
      reader.feed(src.toOpenArray(pos, limit - 1), dst, final = limit == src.len)
    pos += result.decoded.consumed
    result.states.incl result.decoded.state
    case result.decoded.state
    of fsDone:
      break
    of fsNeedInput:
      limit = min(limit + InputSize, src.len)
    of fsNeedOutput:
      discard

proc allocationCount(): int =
  privateAccess(AllocStats)
  getAllocStats().allocCount

template withoutAllocations(label: string, call: untyped): untyped =
  block:
    let before = allocationCount()
    let decoded = call
    let allocated = allocationCount() - before
    doAssert allocated == 0, label & " allocated " & $allocated & " heap blocks"
    decoded

template checkInput(
    decode: untyped,
    format: DeflateFormat,
    src: untyped,
    size: int,
    expected: InflateStatus,
    label: string,
) =
  block:
    var dst = newSeq[byte](size)
    let fixedLabel = astToStr(decode) & ", " & label
    let fixed = withoutAllocations(fixedLabel, decode(src, dst))
    doAssert fixed.status == expected, fixedLabel & " returned " & $fixed.status

    let feedLabel = "initInflater/feed, " & $format & ", " & label
    let (fed, states) = withoutAllocations(feedLabel, feedInPieces(format, src, size))
    # `feed` has a limit, not a buffer to fill: a result shorter than that is `isOk`.
    let fedExpected = if expected == isTooShort: isOk else: expected
    doAssert fed.status == fedExpected, feedLabel & " returned " & $fed.status
    if fedExpected == isOk:
      let total =
        if expected == isTooShort:
          size - 1
        else:
          size
      doAssert fed.total == total, feedLabel & " wrote " & $fed.total & " bytes"
      if size > OutputSize:
        doAssert {fsNeedInput, fsNeedOutput} <= states, feedLabel & " saw " & $states

template checkBytesAndText(
    decode: untyped,
    format: DeflateFormat,
    data: seq[byte],
    size: int,
    expected: InflateStatus,
    label: string,
) =
  block:
    var chars = newString(data.len)
    for i, b in data:
      chars[i] = char(b)
    checkInput(decode, format, data, size, expected, label & ", bytes")
    checkInput(decode, format, chars, size, expected, label & ", text")

template checkFormat(
    decode: untyped,
    format: static DeflateFormat,
    packed: seq[byte],
    size: int,
    kind: string,
    btype: int,
) =
  block:
    let valid = packed
    const BlockOffset =
      case format
      of dfRaw: 0
      of dfZlib: 2
      of dfGzip: 10
    # The two bits after BFINAL select the block type.
    doAssert ((valid[BlockOffset].int shr 1) and 3) == btype,
      kind & ", " & $format & " has the wrong first block type"
    var damaged = valid
    const DamagedStatus = when format == dfRaw: isBadBlockType else: isBadChecksum
    const TruncatedStatus = when format == dfRaw: isTruncated else: isNoChecksum
    when format == dfRaw:
      damaged[0] = 7 # Final block with the reserved type.
    else:
      damaged[^1] = damaged[^1] xor 1
    var inputs = @[
      Input(name: "valid", stream: valid, room: size, status: isOk),
      Input(name: "damaged", stream: damaged, room: size, status: DamagedStatus),
      Input(
        name: "truncated",
        stream: valid[0 ..< valid.high],
        room: size,
        status: TruncatedStatus,
      ),
      Input(name: "short output", stream: valid, room: size - 1, status: isTooLong),
      Input(name: "long output", stream: valid, room: size + 1, status: isTooShort),
    ]
    # Raw Deflate leaves what follows the stream to the caller.
    when format != dfRaw:
      inputs.add Input(
        name: "trailing byte", stream: valid & @[1'u8], room: size, status: isTrailing
      )
    when format == dfGzip:
      var extra = valid[0 ..< 10] & @[3'u8, 0, 1, 2, 3] & valid[10 .. ^1]
      extra[3] = 4 # FEXTRA
      inputs.add Input(name: "extra field", stream: extra, room: size, status: isOk)
      inputs.add Input(
        name: "two members", stream: valid & valid, room: 2 * size, status: isOk
      )
    for input in inputs:
      checkBytesAndText(
        decode, format, input.stream, input.room, input.status, kind & ", " & input.name
      )

block counterDetectsGrowingOutput:
  let packed = deflate(Payload)
  let before = allocationCount()
  let decoded = inflate(packed, Payload.len)
  let allocated = allocationCount() - before
  # refc does not count the blocks of sequences, so under it the zero counts below
  # show nothing about them; the statuses and lengths are still checked.
  when not defined(gcRefc):
    doAssert allocated > 0, "inflate did not register a heap allocation"
  doAssert decoded.ok and decoded.data.len == Payload.len

template checkBlocks(data: string, level: int, kind: string, btype: int) =
  checkFormat(inflateInto, dfZlib, deflate(data, level), data.len, kind, btype)
  checkFormat(inflateRawInto, dfRaw, deflateRaw(data, level), data.len, kind, btype)
  checkFormat(gunzipInto, dfGzip, gzip(data, level), data.len, kind, btype)

checkBlocks(Payload, 6, "fixed", 1)
block largeBlocks:
  var rng = initRand(42)
  var data = newString(100_000)
  for c in data.mitems:
    c = char(ord('a') + rng.rand(15))
  checkBlocks(data, 6, "dynamic", 2)
  checkBlocks(data, 0, "stored", 0)

template checkBadBlock(stream: seq[byte], expected: InflateStatus, kind: string) =
  block:
    let
      raw = stream
      zlib = zlibWrap(raw, [])
      # Ten header bytes, the block, and a trailer that is never reached.
      member = gzip(Payload)[0 ..< 10] & raw & newSeq[byte](8)
    checkBytesAndText(inflateRawInto, dfRaw, raw, 4, expected, kind)
    checkBytesAndText(inflateInto, dfZlib, zlib, 4, expected, kind)
    checkBytesAndText(gunzipInto, dfGzip, member, 4, expected, kind)

block badTable:
  var w = BitWriter()
  var litLens = newSeq[int](257)
  litLens[ord('a')] = 1 # no end-of-block code
  w.dynamicHeader(litLens, [0])
  checkBadBlock(w.finish(), isBadTable, "bad table")

block badDistance:
  var w = BitWriter()
  w.putFixed([Token(value: 3, dist: 1)], true) # a match before any output
  checkBadBlock(w.finish(), isBadDistance, "bad distance")
