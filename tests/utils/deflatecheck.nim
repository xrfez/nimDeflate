## Checks of the whole-buffer calls that several test files of the compressor share.

import std/assertions
import nimDeflate
from nimDeflate/deflate {.all.} import encodeBlocks

proc check*(data: seq[byte], level: int): seq[byte] =
  ## Returns the zlib stream of `data` at `level` after checking it: its flag byte, a
  ## decode back to `data` with status `isOk` that uses every byte, the same bytes on a
  ## second run, and the stored size as a bound. Level 0 must store.
  result = deflate(data, level)
  doAssert result[1].ord == [1, 1, 94, 94, 94, 94, 156, 218, 218, 218][level],
    "level " & $level & " flag byte " & $result[1].ord
  var dst = newSeq[byte](data.len)
  let decoded = inflateInto(result, dst)
  doAssert decoded.status == isOk, $decoded.status & " at size " & $data.len
  doAssert decoded.used == result.len and decoded.written == data.len and dst == data
  doAssert deflate(data, level) == result, "encoding changed on second run"
  let blockBytes = if level == 0: 65535 else: 16383
  let stored = data.len + 6 + 5 * max(1, (data.len + blockBytes - 1) div blockBytes)
  doAssert result.len <= stored, "exceeded stored size"
  if level == 0:
    doAssert result.len == stored and (result[2].ord and 6) == 0,
      "level zero must store"

template checkAppends*(append, packed, data, level: untyped) =
  ## Checks that `append` adds `packed` to an empty target and after a prefix, for a
  ## `seq[byte]` and for a `string` holding the same bytes.
  var emptyBytes: seq[byte] = @[]
  append(emptyBytes, data, level)
  doAssert emptyBytes == packed, "append to empty byte sequence"
  let prefix = @[0x00'u8, 0xFF, 0x41]
  var prefixedBytes = prefix
  append(prefixedBytes, data, level)
  doAssert prefixedBytes == prefix & packed, "append must preserve byte prefix"

  var text = newStringOfCap(packed.len)
  for b in packed:
    text.add char(b)
  var emptyText = ""
  append(emptyText, data, level)
  doAssert emptyText == text, "append to empty string"
  var prefixedText = "\x00\xFFA"
  append(prefixedText, data, level)
  doAssert prefixedText == "\x00\xFFA" & text, "append must preserve string prefix"

proc checkRaw*(data, wrapped: seq[byte], level: int) =
  ## Checks that the raw stream of `data` at `level` is `wrapped` without its 2-byte zlib
  ## header and 4-byte trailer, that `inflateRaw` decodes it to `data` using all of it, and
  ## that `addDeflateRaw` appends it as `checkAppends` expects.
  let raw: seq[byte] = deflateRaw(data, level)
  doAssert raw == wrapped[2 ..< wrapped.len - 4], "raw stream differs from zlib payload"
  let decoded = inflateRaw(raw, limit = data.len)
  doAssert decoded.status == isOk,
    $decoded.status & " for raw size " & $data.len & ", level " & $level
  doAssert decoded.used == raw.len and decoded.data == data
  checkAppends(addDeflateRaw, raw, data, level)

proc streamWith*[T](data: seq[byte], level: int): seq[byte] =
  ## The raw stream when the tables hold positions as `T`.
  result = @[]
  encodeBlocks[T, seq[byte]](result, data, level)
