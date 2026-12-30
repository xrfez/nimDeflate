## Decodes raw Deflate, zlib and gzip streams into caller-owned buffers. The format and
## the result of a call serve `deflater` too.

from ./adler32 import adler32Update
from ./inflate import InflateStatus
import ./[pieceblocks, piecegzip]

export FeedState, InflateStatus

type
  DeflateFormat* = enum ## The format of a stream.
    dfRaw
      ## raw Deflate, no header or checksum. A decoder leaves bytes after the final
      ## block to the caller
    dfZlib
      ## zlib. A decoder needs `final` after the trailer; another byte is `isTrailing`
    dfGzip
      ## gzip. A `Deflater` writes one member; a decoder reads all, and zero padding
      ## at the end

  FeedResult* = object
    ## Progress in one call and cumulative stream counts, decoding or compressing.
    state*: FeedState
      ## `fsNeedInput`: offer more input, or `final` with empty input.
      ## `fsNeedOutput`: offer fresh room and the unconsumed suffix with the
      ## same `final` flag. `fsDone`: read `status`, always `isOk` from a `Deflater`.
    outcome: InflateStatus # meaningful only at fsDone; read it through `status`
    consumed*: int ## Input bytes accepted in this call.
    written*: int
      ## Output bytes written in this call. Take them on every return, also
      ## when a decode ends in `isNoChecksum`. Decoded bytes are unverified until
      ## `status` is `isOk` or `isTrailing`.
    used*: int64
      ## Input bytes since initialization. Compressing, all that were taken. Decoding,
      ## the offset reached, with wrapper failures marked at their start. With
      ## `dfZlib` and `dfGzip` that stays 0 until the header is complete and accepted,
      ## so a caller who may start again with another format keeps what it fed
      ## while `used` is 0.
    total*: int64 ## Output bytes since initialization.

  Phase = enum
    ipBlocks
    ipZlibHeader
    ipZlibTrailer
    ipZlibEnd
    ipGzipHeader
    ipGzipTrailer
    ipGzipEnd
    ipGzipMagic
    ipGzipPadding
    ipDone

  Inflater* = object
    ## Holds the decoder and its history inline. Assignment copies progress.
    ## A default value starts a raw stream with a zero-byte output limit.
    blocks: BlockState
    gzip: GzipMember
    format: DeflateFormat
    phase: Phase
    status: InflateStatus
    fieldBytes: int
    field, checksum: uint32
    used, total: int64
    wrapperBytes, padding: int64

func status*(r: FeedResult): InflateStatus {.inline, raises: [].} =
  ## The outcome when `state` is `fsDone`. Before that, and on a default
  ## `FeedResult`, it is `isTruncated`, never `isOk`.
  # A default field value would not do: `var r: FeedResult` ignores it.
  if r.state == fsDone: r.outcome else: isTruncated

func ok*(r: FeedResult): bool {.inline, raises: [].} =
  ## True when the stream is complete, and a decoded one verified: `state` is `fsDone`
  ## and `status` is `isOk`.
  r.state == fsDone and r.status == isOk

func initFeedResult*(
    state: FeedState, status: InflateStatus, consumed, written: int, used, total: int64
): FeedResult {.inline, raises: [].} =
  ## The result of one call, decoding or compressing. `status` counts only at `fsDone`.
  # `$` prints `outcome`; its enum default is `isOk`, which a pause is not.
  FeedResult(
    state: state,
    outcome: if state == fsDone: status else: isTruncated,
    consumed: consumed,
    written: written,
    used: used,
    total: total,
  )

proc initInflater*(format: DeflateFormat, limit: int64): Inflater {.raises: [].} =
  ## Starts a stream with the given output byte limit. Negative limits count as zero.
  ## The limit for gzip covers all members.
  # `blocks: initBlocks(limit)` here would clear the 47 KB a second time.
  result = Inflater(format: format)
  result.blocks.setLimit(limit)
  case format
  of dfRaw:
    discard
  of dfZlib:
    result.phase = ipZlibHeader
    result.checksum = 1
    result.wrapperBytes = 2
  of dfGzip:
    result.phase = ipGzipHeader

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

proc addBytes(offset: var int64, n: int64) {.inline.} =
  offset += min(n, int64.high - offset)

proc feedZlibField(
    s: var Inflater, src: openArray[byte], pos: var int, final: bool
): bool =
  let header = s.phase == ipZlibHeader
  if s.readField(src, pos, if header: 2 else: 4):
    if header:
      if validHeader(s.field):
        s.field = 0
        s.fieldBytes = 0
        s.phase = ipBlocks
      else:
        s.finish(isBadHeader)
    elif s.field == s.checksum:
      s.used.addBytes(4)
      s.phase = ipZlibEnd
    else:
      s.finish(isBadChecksum)
    result = true
  elif final:
    s.finish(if header: isTruncated else: isNoChecksum)
    result = true

proc resumeOutput(
    s: var BlockState,
    src: openArray[byte],
    dst: var openArray[byte],
    written: int,
    final: bool,
): BlockResult =
  if written == 0:
    result = s.resumeBlocks(src, dst, final)
  else:
    # A nonzero cursor ensures that dst has storage for taking a suffix view.
    result = s.resumeBlocks(src, dst.toOpenArray(written, dst.high), final)

proc feedBlocks(
    s: var Inflater,
    src: openArray[byte],
    dst: var openArray[byte],
    pos, written: var int,
    final: bool,
): FeedState =
  let r =
    if pos < src.len:
      s.blocks.resumeOutput(src.toOpenArray(pos, src.high), dst, written, final)
    else:
      s.blocks.resumeOutput([], dst, written, final)
  pos += r.consumed
  let start = written
  written += r.written
  # The block decoder counts only block data, cumulatively across members.
  s.used = r.used
  s.used.addBytes(s.wrapperBytes)
  s.total = r.total
  if r.written > 0:
    case s.format
    of dfRaw:
      discard
    of dfZlib:
      s.checksum = adler32Update(dst.toOpenArray(start, written - 1), s.checksum)
    of dfGzip:
      s.gzip.recordGzipOutput(dst.toOpenArray(start, written - 1))
  if r.stop == fsDone:
    if r.status != isOk or s.format == dfRaw:
      s.finish(r.status)
    else:
      # resumeBlocks leaves whole lookahead bytes in src at the block boundary.
      s.phase = if s.format == dfGzip: ipGzipTrailer else: ipZlibTrailer
  result = r.stop

proc feedGzipHeader(
    s: var Inflater, src: openArray[byte], pos: var int, final: bool
): bool =
  let start = pos
  let status = s.gzip.readGzipHeader(src, pos)
  s.wrapperBytes.addBytes((pos - start).int64)
  if status == isOk:
    s.phase = ipBlocks
    result = true
  elif status == isBadHeader or final:
    s.finish(status)
    result = true

proc feedGzipTrailer(
    s: var Inflater, src: openArray[byte], pos: var int, final: bool
): bool =
  let status = s.gzip.readGzipTrailer(src, pos)
  if status == isOk:
    s.used.addBytes(8)
    s.wrapperBytes.addBytes(8)
    s.phase = ipGzipEnd
    result = true
  elif status == isBadChecksum or final:
    s.finish(status)
    result = true

proc feedGzipEnd(
    s: var Inflater, src: openArray[byte], pos: var int, final: bool
): bool =
  if s.phase == ipGzipEnd and pos < src.len:
    case src[pos]
    of GzipPrefix[0]:
      inc pos
      s.phase = ipGzipMagic
    of 0:
      s.phase = ipGzipPadding
    else:
      s.finish(isTrailing)

  case s.phase
  of ipGzipMagic:
    if pos < src.len:
      if src[pos] == GzipPrefix[1]:
        s.blocks.resetMember()
        s.gzip = nextGzipMember()
        s.wrapperBytes.addBytes(1)
        s.phase = ipGzipHeader
      else:
        s.finish(isTrailing)
  of ipGzipPadding:
    let start = pos
    while pos < src.len:
      if src[pos] != 0:
        s.finish(isTrailing)
        return true
      inc pos
    s.padding.addBytes((pos - start).int64)
  else:
    discard

  if final:
    case s.phase
    of ipGzipEnd, ipGzipPadding:
      s.used.addBytes(s.padding)
      s.finish(isOk)
    of ipGzipMagic:
      s.finish(isTruncated)
    else:
      discard
  result = s.phase notin {ipGzipEnd, ipGzipMagic, ipGzipPadding}

proc feed*(
    s: var Inflater, src: openArray[byte], dst: var openArray[byte], final = false
): FeedResult {.raises: [].} =
  ## Decodes as far as input and room in `dst` allow. `src` and `dst` must not
  ## overlap. Advance by
  ## `consumed` and take `written` bytes on every return; they stand at the
  ## start of `dst`. On `fsNeedInput` all of `src` was taken: offer more input
  ## or signal `final` with empty input. On `fsNeedOutput`, offer fresh room
  ## and the unconsumed suffix with the same `final` flag. Raw streams leave
  ## any suffix to the caller. Zlib and gzip require `final` for `isOk`. Gzip
  ## checks all members and may accept tentative padding or the first magic
  ## byte of a new member ahead of `used`. After `fsDone`, subsequent calls
  ## return the same outcome and zero deltas.
  var pos, written: int
  var stop = fsNeedInput
  while true:
    case s.phase
    of ipZlibHeader, ipZlibTrailer:
      if not s.feedZlibField(src, pos, final):
        break
    of ipBlocks:
      let state = s.feedBlocks(src, dst, pos, written, final)
      if state != fsDone:
        stop = state
        break
    of ipZlibEnd:
      if pos < src.len:
        s.finish(isTrailing)
      elif final:
        s.finish(isOk)
      else:
        break
    of ipGzipHeader:
      if not s.feedGzipHeader(src, pos, final):
        break
    of ipGzipTrailer:
      if not s.feedGzipTrailer(src, pos, final):
        break
    of ipGzipEnd, ipGzipMagic, ipGzipPadding:
      if not s.feedGzipEnd(src, pos, final):
        break
    of ipDone:
      stop = fsDone
      break
  result = initFeedResult(stop, s.status, pos, written, s.used, s.total)
