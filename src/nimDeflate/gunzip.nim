## Reads gzip files (RFC 1952), concatenating the output of all members.

from ./crc32 import crc32
import ./inflate

const
  HeaderCrc = 2
  Extra = 4
  Name = 8
  Comment = 16

func read16(src: openArray[byte], pos: int): int =
  src[pos].int or (src[pos + 1].int shl 8)

func read32(src: openArray[byte], pos: int): uint32 =
  read16(src, pos).uint32 or (read16(src, pos + 2).uint32 shl 16)

proc header(src: openArray[byte], pos: var int): InflateStatus =
  let first = pos
  template require(n: int) =
    if n > src.len - pos:
      return isTruncated

  # Reject a wrong byte even if the rest of the header is missing.
  for expected in [0x1f'u8, 0x8b, 8]:
    require(1)
    if src[pos] != expected:
      return isBadHeader
    inc pos
  require(1)
  let flags = src[pos]
  if (flags and 0xe0) != 0:
    return isBadHeader
  require(7)
  pos += 7
  # The order of the file (RFC 1952), not of the bits.
  for flag in [Extra, Name, Comment, HeaderCrc]:
    if (flags.int and flag) != 0:
      case flag
      of Extra:
        require(2)
        let size = read16(src, pos)
        pos += 2
        require(size)
        pos += size
      of Name, Comment:
        let size = find(src.toOpenArray(pos, src.high), 0'u8)
        if size < 0:
          return isTruncated
        pos += size + 1
      else:
        require(2)
        let sum = crc32(src.toOpenArray(first, pos - 1))
        if (sum and 0xffff).int != read16(src, pos):
          return isBadHeader
        pos += 2
  result = isOk

proc trailer(src, data: openArray[byte], pos: int): InflateStatus =
  if src.len - pos < 8:
    result = isNoChecksum
  elif read32(src, pos) != crc32(data) or
      read32(src, pos + 4) != (data.len.uint64 and 0xffffffff'u64):
    result = isBadChecksum
  else:
    result = isOk

func nextMember(src: openArray[byte], pos: int): bool =
  # A lone first magic byte starts a truncated member.
  case src.len - pos
  of 0:
    false
  of 1:
    src[pos] == 0x1f
  else:
    read16(src, pos) == 0x8b1f

proc decodeGzip(src: openArray[byte], dst: var auto, limit: int): InflateResult =
  template checkWrapper(step: InflateStatus) =
    result.status = step
    if not result.ok:
      return

  while true:
    var pos = result.used
    checkWrapper header(src, pos)
    let start = result.written
    result = decodeBlocks(src.toOpenArray(pos, src.high), dst, limit, start)
    result.used += pos
    if not result.ok:
      return
    if result.written == start:
      # an empty member may have no storage to take a view of
      checkWrapper trailer(src, src.toOpenArray(0, -1), result.used)
    else:
      checkWrapper trailer(src, dst.toOpenArray(start, result.written - 1), result.used)
    result.used += 8
    if not nextMember(src, result.used):
      break

  when dst isnot seq[byte]:
    if result.written < dst.len:
      result.status = isTooShort
  # Only a suffix consisting entirely of zeros belongs to the file.
  for i in result.used ..< src.len:
    if src[i] != 0:
      if result.ok:
        result.status = isTrailing
      return
  result.used = src.len

proc gunzipInto*(
    src: openArray[byte], dst: var openArray[byte]
): InflateResult {.raises: [].} =
  ## Decodes all gzip members in `src` into `dst`, a buffer of the exact total
  ## size, without heap allocation. Checks header CRCs and skips header fields.
  ## `written` includes earlier members and any bytes decoded before failure.
  ## A valid short result gives `isTooShort` even if extra bytes follow it.
  ## Zero padding at the end counts toward `used`. Other trailing bytes do not.
  ## `src` and `dst` must not overlap.
  result = decodeGzip(src, dst, dst.len)

proc gunzip*(src: openArray[byte], limit: int, sizeHint = 0): Inflated {.raises: [].} =
  ## Decodes all gzip members in `src` up to a total of `limit` bytes. Negative
  ## limits count as zero. A positive `sizeHint` reserves at most the limit and
  ## `src.len * 1032` bytes. Checks header CRCs and skips header fields.
  ## On failure `data` keeps the decoded prefix. `used` stops before a bad or
  ## cut header, or at the end of the blocks for a missing or invalid trailer.
  ## Final zero padding is accepted. Other trailing bytes give `isTrailing`
  ## with `used` just after the last verified member.
  let bound = outputBound(src.len, limit)
  var data = newSeqUninit[byte](clamp(sizeHint, 0, bound))
  let decoded = decodeGzip(src, data, bound)
  data.setLen(decoded.written)
  data.trimExcess(decoded.written)
  result = Inflated(status: decoded.status, data: data, used: decoded.used)
