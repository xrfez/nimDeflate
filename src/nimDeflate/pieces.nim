## Decodes raw Deflate and zlib streams into caller-owned buffers.

from ./adler32 import adler32Update
from ./inflate import InflateStatus
import ./pieceblocks

export FeedState, InflateStatus

type
  InflateFormat* = enum ## The expected input format.
    ifRaw ## raw Deflate: the caller keeps any bytes after the final block
    ifZlib ## zlib: pass `final` after the trailer, or another byte is `isTrailing`

  FeedResult* = object ## Progress in one call and cumulative stream counts.
    consumed*: int64 ## Input bytes accepted in this call.
    written*: int64
      ## Output bytes written in this call. Take them on every return, also
      ## when the stream ends in `isNoChecksum`. Until `isOk` they are unverified.
    used*: int64 ## Input offset reached, with wrapper failures marked at their start.
    total*: int64 ## Output bytes since initialization.
    case state*: FeedState
    of fsDone:
      status*: InflateStatus ## Outcome of the completed decode.
    else:
      discard

  Phase = enum
    ipBlocks
    ipHeader
    ipTrailer
    ipEnd
    ipDone

  Inflater* = object
    ## Holds the decoder and its history inline. Assignment copies progress.
    ## A default value starts a raw stream with a zero-byte output limit.
    blocks: BlockState
    format: InflateFormat
    phase: Phase
    status: InflateStatus
    fieldBytes: int
    field, checksum: uint32
    used, total: int64

proc initInflater*(format: InflateFormat, limit: int64): Inflater {.raises: [].} =
  ## Starts a stream with the given output byte limit. Negative limits count as zero.
  result = Inflater(blocks: initBlocks(limit), format: format)
  if format == ifZlib:
    result.phase = ipHeader
    result.checksum = 1

proc finish(s: var Inflater, status: InflateStatus) =
  s.phase = ipDone
  s.status = status

proc readField(s: var Inflater, src: openArray[byte], pos: var int, width: int): bool =
  let n = min(width - s.fieldBytes, src.len - pos)
  for i in pos ..< pos + n:
    s.field = (s.field shl 8) or src[i].uint32
  pos += n
  s.fieldBytes += n
  result = s.fieldBytes == width

func validHeader(header: uint32): bool =
  let cmf = header shr 8
  let flg = header and 0xFF
  (cmf and 15) == 8 and (cmf shr 4) <= 7 and header mod 31 == 0 and (flg and 0x20) == 0

proc addWrapperBytes(s: var Inflater, n: int64) =
  s.used += min(n, int64.high - s.used)

proc feedBlocks(
    s: var Inflater,
    src: openArray[byte],
    dst: var openArray[byte],
    pos, written: var int,
    final: bool,
): FeedState =
  let r = s.blocks.resumeBlocks(src.toOpenArray(pos, src.high), dst, final)
  pos += r.consumed
  written = r.written
  # The block decoder counts from the first block, so the header is added
  # again on every call, not once.
  s.used = r.used
  s.total = r.total
  if s.format == ifZlib:
    s.addWrapperBytes(2)
    s.checksum = adler32Update(dst.toOpenArray(0, written - 1), s.checksum)
  if r.stop == fsDone:
    if r.status == isOk and s.format == ifZlib:
      # resumeBlocks leaves whole lookahead bytes in src at the block boundary.
      s.phase = ipTrailer
    else:
      s.finish(r.status)
  result = r.stop

proc feed*(
    s: var Inflater, src: openArray[byte], dst: var openArray[byte], final = false
): FeedResult {.raises: [].} =
  ## Decodes as far as disjoint input and output buffers allow. Advance by
  ## `consumed` and take `written` bytes on every return; they stand at the
  ## start of `dst`. On `fsNeedInput` all of `src` was taken: offer more input
  ## or signal `final` with empty input. On `fsNeedOutput`, offer fresh room
  ## and the unconsumed suffix with the same `final` flag. `status` exists only
  ## with `fsDone`. Raw streams leave any suffix to the caller. Zlib waits for
  ## `final` after its trailer and reports `isTrailing` if another byte arrives.
  ## After `fsDone`, subsequent calls return the same outcome and zero deltas.
  var pos, written: int
  var stop = fsNeedInput
  while true:
    case s.phase
    of ipHeader:
      if s.readField(src, pos, 2):
        if validHeader(s.field):
          s.field = 0
          s.fieldBytes = 0
          s.phase = ipBlocks
        else:
          s.finish(isBadHeader)
      elif final:
        s.finish(isTruncated)
      else:
        break
    of ipBlocks:
      let state = s.feedBlocks(src, dst, pos, written, final)
      if state != fsDone:
        stop = state
        break
    of ipTrailer:
      if s.readField(src, pos, 4):
        if s.field == s.checksum:
          s.addWrapperBytes(4)
          s.phase = ipEnd
        else:
          s.finish(isBadChecksum)
      elif final:
        s.finish(isNoChecksum)
      else:
        break
    of ipEnd:
      if pos < src.len:
        s.finish(isTrailing)
      elif final:
        s.finish(isOk)
      else:
        break
    of ipDone:
      return FeedResult(
        state: fsDone,
        status: s.status,
        consumed: pos.int64,
        written: written.int64,
        used: s.used,
        total: s.total,
      )
  result = FeedResult(
    state: stop,
    consumed: pos.int64,
    written: written.int64,
    used: s.used,
    total: s.total,
  )
