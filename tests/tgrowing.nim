## Bounded output for raw Deflate and zlib, including partial blocks and matches.
## Seen to fail with growth unclamped, the final trim omitted, a partial match
## discarded, the stored length trusted or the wrong end reported, a negative
## limit let through, and the checksum and trailing-byte checks skipped.
## It also failed without `Inflated`, with unnecessary growth, without match
## growth, and with stored copies allowed past their input, output, or declared
## length, or attempted when empty.
## Keeping `isTruncated` for a cut checksum failed with the complete output.
## Returning false from `ok` failed for a complete empty stream.

import std/[assertions, sequtils]
import nimDeflate
import utils/deflatewrite

proc growing(src: openArray[byte], limit: int, raw: bool): Inflated {.raises: [].} =
  if raw:
    result = inflateRaw(src, limit)
  else:
    result = inflate(src, limit)

proc main*() =
  let data = repeat(@[97'u8, 98, 99], 4).concat()
  for raw in [true, false]:
    block empty:
      doAssert growing([], 0, raw).status == isTruncated
      for stream in [deflateStored([]), deflateFixed([]), deflateDynamic([])]:
        let src =
          if raw:
            stream
          else:
            zlibWrap(stream, [])
        let zero = growing(src, 0, raw)
        doAssert zero.ok and zero.data.len == 0 and zero.used == src.len,
          "ok must accept a complete empty stream"

    block small:
      let literals = @[1'u8, 2, 3, 4, 5, 6]
      let src =
        if raw:
          deflateFixed(literals)
        else:
          zlibFixed(literals)
      let tiny = growing(src, int.high, raw)
      doAssert tiny.data == literals and tiny.status == isOk, "lost literals"
      doAssert tiny.data.capacity <= 2 * literals.len, "excess literal capacity"

    block bomb:
      # A dynamic block expanding to one MiB of zeros.
      let stream =
        @[0xed'u8, 0xc1, 0x31, 1, 0, 0, 0, 0xc2, 0xa0, 0xf5, 0x4f, 0x6d, 8, 0x5f, 0xa0] &
        repeat(0'u8, 1016) & @[0x3e'u8, 3]
      let zeros = newSeq[byte](1 shl 20)
      let src =
        if raw:
          stream
        else:
          zlibWrap(stream, zeros)
      doAssert zeros.len >= 1000 * src.len
      let full = growing(src, int.high, raw)
      doAssert full.status == isOk and full.data == zeros
      for limit in [1024, 4097, 65_537, zeros.len - 1]:
        let part = growing(src, limit, raw)
        doAssert part.status == isTooLong and part.data.len == limit,
          "bomb passed limit"
        doAssert part.data.capacity <= 2 * limit, "bomb holds too much memory"
        doAssert part.data == zeros[0 ..< limit]

    block limits:
      for stream in [deflateFixed(data), deflateDynamic(data), deflateStored(data)]:
        let src =
          if raw:
            stream
          else:
            zlibWrap(stream, data)
        for limit in -1 ..< data.len:
          let short = growing(src, limit, raw)
          doAssert short.status == isTooLong,
            "limit " & $limit & " gave " & $short.status
          doAssert short.data == data[0 ..< max(0, limit)],
            "lost bytes before the limit"
        for limit in [data.len, data.len + 1, int.high]:
          let full = growing(src, limit, raw)
          doAssert full.status == isOk, "limit " & $limit & " gave " & $full.status
          doAssert full.data == data and full.used == src.len
          doAssert full.data.capacity <= 2 * data.len, "excess capacity on short stream"
        let padded = growing(src & @[0'u8], 100, raw)
        doAssert padded.status == (if raw: isOk else: isTrailing),
          "trailing byte missed"
        doAssert padded.data == data and padded.used == src.len

    block everyCut:
      for stream in [deflateStored(data), deflateFixed(data), deflateDynamic(data)]:
        let src =
          if raw:
            stream
          else:
            zlibWrap(stream, data)
        let blockEnd =
          if raw:
            src.len
          else:
            src.len - 4
        for size in 0 ..< blockEnd:
          let cut = src[0 ..< size]
          let part = growing(cut, int.high, raw)
          doAssert part.status == isTruncated,
            "cut at " & $size & " gave " & $part.status
          if (stream[0] and 6) == 0:
            # Five stored header bytes, plus the two zlib header bytes if present.
            let count = clamp(size - (if raw: 5 else: 7), 0, data.len)
            doAssert part.data == data[0 ..< count], "lost stored bytes"
          else:
            var dst = newSeq[byte](data.len)
            let fixed =
              if raw:
                inflateRawInto(cut, dst)
              else:
                inflateInto(cut, dst)
            doAssert part.data == dst[0 ..< fixed.written], "lost coded bytes"
            doAssert part.used == fixed.used

    block storedClaim:
      let header = @[1'u8, 255, 255, 0, 0]
      let cut = (if raw: header else: @[0x78'u8, 0x9C] & header) & data
      for limit in [data.len - 1, data.len, int.high]:
        let part = growing(cut, limit, raw)
        let count = min(limit, data.len)
        let expected = if limit < data.len: isTooLong else: isTruncated
        doAssert part.status == expected,
          "stored limit " & $limit & " gave " & $part.status
        doAssert part.data == data[0 ..< count] and
          part.used == cut.len - data.len + count
        doAssert part.data.capacity <= 2 * count, "believed the stored length"

    block damaged:
      var w = BitWriter()
      w.putStored(data, false)
      w.put(7, 3) # reserved block type
      let stream = w.finish()
      let src =
        if raw:
          stream
        else:
          zlibWrap(stream, data)
      let bad = growing(src, int.high, raw)
      doAssert bad.status == isBadBlockType and bad.data == data,
        "lost block before damage"

  block checksum:
    var z = zlibDynamic(data)
    z[^1] = z[^1] xor 1
    let wrong = inflate(z, int.high)
    doAssert wrong.status == isBadAdler and wrong.data == data,
      "wrong checksum or lost bytes"
    doAssert wrong.used == z.len - 4
    for output in [newSeq[byte](), data]:
      for stream in [zlibStored(output), zlibFixed(output), zlibDynamic(output)]:
        let blockEnd = stream.len - 4
        for size in blockEnd ..< stream.len:
          for limit in [output.len, output.len + 1, 100]:
            let missing = inflate(stream.toOpenArray(0, size - 1), limit)
            doAssert missing.status == isNoAdler, "cut checksum gave " & $missing.status
            doAssert not missing.ok and missing.data == output and
              missing.used == blockEnd
          if output.len > 0:
            doAssert inflate(stream.toOpenArray(0, size - 1), output.len - 1).status ==
              isTooLong
    doAssert inflate([0'u8, 0], 100).status == isBadHeader

when isMainModule:
  main()
