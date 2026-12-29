## Counts heap allocations for fixed-buffer and incremental decodes of valid,
## damaged and truncated streams, with byte and text input.
## A `newSeq` for the dynamic block code lengths failed the `inflateInto` check.
## A `newSeq` before returning `fsNeedInput` failed the `initInflater/feed` check.

when not declared(getAllocStats):
  echo "SKIP tnoalloc: getAllocStats is unavailable on Nim ", NimVersion
else:
  import std/[assertions, importutils, random]
  import nimDeflate

  const
    Payload = "hello, hello"
    InputSize = 1000
    OutputSize = 700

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
      doAssert fed.status == expected, feedLabel & " returned " & $fed.status
      if expected == isOk:
        doAssert fed.total == size, feedLabel & " wrote " & $fed.total & " bytes"
        if size > OutputSize:
          doAssert {fsNeedInput, fsNeedOutput} <= states, feedLabel & " saw " & $states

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
      for (name, data, expected) in [
        ("valid", valid, isOk),
        ("damaged", damaged, DamagedStatus),
        ("truncated", valid[0 ..< valid.high], TruncatedStatus),
      ]:
        var chars = newString(data.len)
        for i, b in data:
          chars[i] = char(b)
        checkInput(decode, format, data, size, expected, kind & ", " & name & ", bytes")
        checkInput(decode, format, chars, size, expected, kind & ", " & name & ", text")

  block counterDetectsGrowingOutput:
    let packed = deflate(Payload)
    let before = allocationCount()
    let decoded = inflate(packed, Payload.len)
    let allocated = allocationCount() - before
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
