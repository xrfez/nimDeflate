## Reads the gzip header and trailer across buffer boundaries.

from ./crc32 import crc32Update
from ./inflate import InflateStatus

const
  GzipPrefix* = [0x1F'u8, 0x8B, 8] ## Magic bytes and compression method.
  HeaderCrc = 2
  Extra = 4
  Name = 8
  Comment = 16

type
  HeaderPhase = enum
    ghFixed
    ghExtraLength
    ghExtra
    ghName
    ghComment
    ghCrc
    ghDone

  GzipHeader = object
    phase: HeaderPhase
    flags: byte
    fixedBytes, fieldBytes, extraLeft: int
    value: uint16
    checksum: uint32

  GzipMember* = object
    ## Header progress and checksums for a single member, held inline.
    header: GzipHeader
    checksum, size: uint32
    trailer: uint64
    trailerBytes: int

proc nextGzipMember*(): GzipMember {.raises: [].} =
  ## Starts a new member whose first magic byte was already accepted.
  result.header.fixedBytes = 1
  result.header.checksum = crc32Update([GzipPrefix[0]], 0)

proc nextField(h: var GzipHeader) =
  # Fields occur in file order. Clear each flag when its field becomes current.
  if (h.flags and Extra) != 0:
    h.flags = h.flags xor Extra
    h.phase = ghExtraLength
  elif (h.flags and Name) != 0:
    h.flags = h.flags xor Name
    h.phase = ghName
  elif (h.flags and Comment) != 0:
    h.flags = h.flags xor Comment
    h.phase = ghComment
  elif (h.flags and HeaderCrc) != 0:
    h.phase = ghCrc
  else:
    h.phase = ghDone

proc readFixed(h: var GzipHeader, src: openArray[byte], pos: var int): InflateStatus =
  while h.fixedBytes < 10 and pos < src.len:
    let b = src[pos]
    inc pos
    if h.fixedBytes < GzipPrefix.len:
      if b != GzipPrefix[h.fixedBytes]:
        return isBadHeader
    elif h.fixedBytes == 3:
      if (b and 0xE0) != 0:
        return isBadHeader
      h.flags = b
    inc h.fixedBytes
  result = if h.fixedBytes == 10: isOk else: isTruncated

proc read16(h: var GzipHeader, src: openArray[byte], pos: var int): bool =
  while h.fieldBytes < 2 and pos < src.len:
    h.value = h.value or (src[pos].uint16 shl (h.fieldBytes * 8))
    inc h.fieldBytes
    inc pos
  result = h.fieldBytes == 2

proc skipText(src: openArray[byte], pos: var int): bool =
  for i in pos ..< src.len:
    if src[i] == 0:
      pos = i + 1
      return true
  pos = src.len

proc readHeaderData(
    h: var GzipHeader, src: openArray[byte], pos: var int
): InflateStatus =
  result = isTruncated
  while h.phase < ghCrc:
    case h.phase
    of ghFixed:
      let status = h.readFixed(src, pos)
      if status != isOk:
        return status
      h.nextField()
    of ghExtraLength:
      if not h.read16(src, pos):
        break
      h.extraLeft = h.value.int
      h.value = 0
      h.fieldBytes = 0
      h.phase = ghExtra
    of ghExtra:
      let n = min(h.extraLeft, src.len - pos)
      pos += n
      h.extraLeft -= n
      if h.extraLeft != 0:
        break
      h.nextField()
    of ghName, ghComment:
      if not skipText(src, pos):
        break
      h.nextField()
    of ghCrc, ghDone:
      discard
  if h.phase >= ghCrc:
    result = isOk

proc readGzipHeader*(
    m: var GzipMember, src: openArray[byte], pos: var int
): InflateStatus {.raises: [].} =
  ## Advances over header fields. An incomplete header gives `isTruncated`.
  let start = pos
  result = m.header.readHeaderData(src, pos)
  if pos > start:
    m.header.checksum = crc32Update(src.toOpenArray(start, pos - 1), m.header.checksum)
  if m.header.phase == ghCrc:
    if m.header.read16(src, pos):
      if m.header.value == (m.header.checksum and 0xFFFF).uint16:
        m.header.phase = ghDone
      else:
        result = isBadHeader
    else:
      result = isTruncated

proc recordGzipOutput*(m: var GzipMember, data: openArray[byte]) {.raises: [].} =
  ## Counts and checksums newly decoded bytes, with the size modulo 2^32.
  m.checksum = crc32Update(data, m.checksum)
  m.size += data.len.uint32

proc readGzipTrailer*(
    m: var GzipMember, src: openArray[byte], pos: var int
): InflateStatus {.raises: [].} =
  ## Checks the complete little-endian trailer. A short trailer gives `isNoChecksum`.
  while m.trailerBytes < 8 and pos < src.len:
    m.trailer = m.trailer or (src[pos].uint64 shl (m.trailerBytes * 8))
    inc m.trailerBytes
    inc pos
  if m.trailerBytes < 8:
    result = isNoChecksum
  elif m.trailer != ((m.size.uint64 shl 32) or m.checksum.uint64):
    result = isBadChecksum
  else:
    result = isOk
