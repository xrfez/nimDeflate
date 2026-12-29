## Counts heap allocations for fixed-buffer and incremental decodes of valid,
## damaged and truncated streams, with byte and text input.
## Copying the input into a `newSeq` in `inflateInto` failed with
## "inflateInto, valid, bytes allocated 1 heap blocks".

when not declared(getAllocStats):
  echo "SKIP tnoalloc: getAllocStats is unavailable on Nim ", NimVersion
else:
  import std/[assertions, importutils]
  import nimDeflate

  const Payload = "hello, hello"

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
      expected: InflateStatus,
      label: string,
  ) =
    block:
      var dst: array[Payload.len, byte]
      let fixedLabel = astToStr(decode) & ", " & label
      let fixed = withoutAllocations(fixedLabel, decode(src, dst))
      doAssert fixed.status == expected, fixedLabel & " returned " & $fixed.status

      let feedLabel = "initInflater/feed, " & $format & ", " & label
      let fed = withoutAllocations(feedLabel):
        var reader = initInflater(format, Payload.len)
        reader.feed(src, dst, final = true)
      doAssert fed.state == fsDone, feedLabel & " returned " & $fed.state
      doAssert fed.status == expected, feedLabel & " returned " & $fed.status

  template checkFormat(
      decode: untyped, format: static DeflateFormat, packed: seq[byte]
  ) =
    block:
      let valid = packed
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
        checkInput(decode, format, data, expected, name & ", bytes")
        checkInput(decode, format, chars, expected, name & ", text")

  block counterDetectsGrowingOutput:
    let packed = deflate(Payload)
    let before = allocationCount()
    let decoded = inflate(packed, Payload.len)
    let allocated = allocationCount() - before
    doAssert allocated > 0, "inflate did not register a heap allocation"
    doAssert decoded.ok and decoded.data.len == Payload.len

  checkFormat(inflateInto, dfZlib, deflate(Payload))
  checkFormat(inflateRawInto, dfRaw, deflateRaw(Payload))
  checkFormat(gunzipInto, dfGzip, gzip(Payload))
