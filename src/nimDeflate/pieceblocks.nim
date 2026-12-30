## Decodes raw Deflate blocks into a caller's buffers across calls.

import hufftables
from inflate import InflateStatus
import private/inflatekernel

type
  FeedState* = enum ## What the caller can do after a call of `feed`.
    fsNeedInput ## offer input
    fsNeedOutput ## offer room
    fsDone ## read `status`

  BlockResult* = object ## Progress in one call and cumulative stream counts.
    stop*: FeedState
    status*: InflateStatus ## Outcome when `stop` is `fsDone`.
    consumed*: int ## Input bytes accepted in this call.
    written*: int ## Output bytes produced in this call, including on failure.
    used*: int64 ## Accepted input, saturated at int64.high, less whole unread bytes.
    total*: int64 ## Output bytes since initialization.

  Phase = enum
    bpHeader
    bpStoredLength
    bpStored
    bpHlit
    bpHdist
    bpHclen
    bpClLengths
    bpLengths
    bpRepeat
    bpSymbol
    bpLiteral
    bpLengthExtra
    bpDistance
    bpDistanceExtra
    bpMatch
    bpDone

  Step = enum
    bsContinue
    bsNeedInput
    bsNeedOutput
    bsDone

  BlockState* = object
    ## Owns all state inline. Assignment copies decoding progress and history.
    ## A default value starts a raw stream with a zero-byte output limit.
    rd: Reader
    phase: Phase
    status: InflateStatus
    lastBlock, fixed: bool
    pending, distance, extra: int
    hlit, hdist, hclen, lengthIndex, repeatSymbol: int
    clLengths: array[19, uint8]
    lengths: array[286 + 30, uint8]
    lit, dist: Huff
    history: History
    limit, total, accepted: int64

func setLimit*(s: var BlockState, limit: int64) {.inline.} =
  ## Sets the output byte limit of a new `s`. A negative limit counts as zero.
  s.limit = max(0'i64, limit)

func initBlocks*(limit: int64): BlockState =
  ## Starts a raw stream with a byte limit. A negative limit counts as zero.
  result = BlockState()
  result.setLimit(limit)

proc resetMember*(s: var BlockState) {.raises: [].} =
  ## Starts another raw stream after a member ends, preserving cumulative counts
  ## and the output limit. The next member starts with an empty history.
  s.rd = Reader()
  s.phase = bpHeader
  s.status = isOk
  s.history.next = 0
  s.history.len = 0

proc finish(s: var BlockState, status: InflateStatus): Step {.inline.} =
  s.phase = bpDone
  s.status = status
  result = bsDone

proc endBlock(s: var BlockState): Step {.inline.} =
  if s.lastBlock:
    result = s.finish(isOk)
  else:
    s.phase = bpHeader
    result = bsContinue

proc appendByte(rd: var Reader, src: openArray[byte]) {.inline.} =
  rd.buf = rd.buf or (src[rd.pos].uint64 shl rd.cnt)
  inc rd.pos
  inc rd.cnt, 8

proc needBits(rd: var Reader, src: openArray[byte], n: int): bool {.inline.} =
  while rd.cnt < n and rd.pos < src.len:
    rd.appendByte(src)
  result = rd.cnt >= n

func takeBits(rd: var Reader, n: int): int {.inline.} =
  result = int(rd.buf and ((1'u64 shl n) - 1))
  rd.drop(n)

proc readBits(
    rd: var Reader, src: openArray[byte], n: int, value: var int
): bool {.inline.} =
  result = rd.needBits(src, n)
  if result:
    value = rd.takeBits(n)

proc readSymbol(h: Huff, rd: var Reader, src: openArray[byte]): int {.inline.} =
  result = h.decodeSym(rd)
  while result == -1 and rd.pos < src.len:
    rd.appendByte(src)
    result = h.decodeSym(rd)

proc readHeader(s: var BlockState, src: openArray[byte]): Step =
  var bits: int
  if s.rd.readBits(src, 3, bits):
    s.lastBlock = (bits and 1) != 0
    result = bsContinue
    case bits shr 1
    of 0:
      s.rd.drop(s.rd.cnt and 7)
      s.phase = bpStoredLength
    of 1:
      s.fixed = true
      s.phase = bpSymbol
    of 2:
      s.fixed = false
      s.phase = bpHlit
    else:
      result = s.finish(isBadBlockType)
  else:
    result = bsNeedInput

proc readStoredLength(s: var BlockState, src: openArray[byte]): Step =
  if s.rd.needBits(src, 32):
    let n = s.rd.takeBits(16)
    let complement = s.rd.takeBits(16)
    if n == (complement xor 0xFFFF):
      s.pending = n
      s.phase = bpStored
      result = bsContinue
    else:
      result = s.finish(isBadStored)
  else:
    result = bsNeedInput

proc noOutputRoom(s: var BlockState, written: int): Step {.inline.} =
  if written.int64 == s.limit - s.total:
    result = s.finish(isTooLong)
  else:
    result = bsNeedOutput

proc copyStored(
    s: var BlockState, src: openArray[byte], dst: var openArray[byte], written: var int
): Step =
  let n = min(s.pending, min(src.len - s.rd.pos, dst.len - written))
  if n > 0:
    copyMem(addr dst[written], addr src[s.rd.pos], n)
    inc s.rd.pos, n
    inc written, n
    dec s.pending, n
  if s.pending == 0:
    result = s.endBlock()
  elif s.rd.pos == src.len:
    # At the limit, a missing stored byte still takes precedence over excess output.
    result = bsNeedInput
  else:
    result = s.noOutputRoom(written)

proc readTableCounts(s: var BlockState, src: openArray[byte]): Step =
  var bits: int
  result = bsNeedInput
  case s.phase
  of bpHlit:
    if s.rd.readBits(src, 5, bits):
      s.hlit = bits + 257
      s.phase = bpHdist
      result = bsContinue
  of bpHdist:
    if s.rd.readBits(src, 5, bits):
      s.hdist = bits + 1
      s.phase = bpHclen
      result = bsContinue
  of bpHclen:
    if s.rd.readBits(src, 4, bits):
      # Match the whole-buffer reader's fault order on incomplete headers.
      if s.hlit > 286 or s.hdist > 30:
        result = s.finish(isBadTable)
      else:
        s.hclen = bits + 4
        s.clLengths = default(typeof(s.clLengths))
        s.lengths = default(typeof(s.lengths)) # `readRepeat` skips over zeros
        s.lengthIndex = 0
        s.phase = bpClLengths
        result = bsContinue
  else:
    discard

proc readClLengths(s: var BlockState, src: openArray[byte]): Step =
  while s.lengthIndex < s.hclen:
    var bits: int
    if not s.rd.readBits(src, 3, bits):
      return bsNeedInput
    s.clLengths[ClOrder[s.lengthIndex]] = bits.uint8
    inc s.lengthIndex
  if s.lit.build(s.clLengths, false):
    s.lengthIndex = 0
    s.phase = bpLengths
    result = bsContinue
  else:
    result = s.finish(isBadTable)

proc buildTables(s: var BlockState): Step =
  if s.lengths[256] == 0 or not s.lit.build(s.lengths.toOpenArray(0, s.hlit - 1), true) or
      not s.dist.build(s.lengths.toOpenArray(s.hlit, s.hlit + s.hdist - 1), true):
    result = s.finish(isBadTable)
  else:
    s.lit.buildWide(false)
    s.dist.buildWide(true)
    s.phase = bpSymbol
    result = bsContinue

proc readRepeat(s: var BlockState, src: openArray[byte]): Step =
  let width =
    if s.repeatSymbol == 16:
      2
    elif s.repeatSymbol == 17:
      3
    else:
      7
  var bits: int
  if s.rd.readBits(src, width, bits):
    let count = bits + (if s.repeatSymbol == 18: 11 else: 3)
    if count > s.hlit + s.hdist - s.lengthIndex:
      result = s.finish(isBadTable)
    else:
      let value =
        if s.repeatSymbol == 16:
          s.lengths[s.lengthIndex - 1]
        else:
          0'u8
      # A run of zeros only moves on: `lengths` is cleared for each block.
      if value != 0:
        for i in s.lengthIndex ..< s.lengthIndex + count:
          s.lengths[i] = value
      s.lengthIndex += count
      s.phase = bpLengths
      result = bsContinue
  else:
    result = bsNeedInput

proc readTables(s: var BlockState, src: openArray[byte]): Step =
  case s.phase
  of bpHlit .. bpHclen:
    result = s.readTableCounts(src)
  of bpClLengths:
    result = s.readClLengths(src)
  of bpRepeat:
    result = s.readRepeat(src)
  of bpLengths:
    if s.lengthIndex == s.hlit + s.hdist:
      result = s.buildTables()
    else:
      let sym = s.lit.readSymbol(s.rd, src)
      case sym
      of -1:
        result = bsNeedInput
      of -2:
        result = s.finish(isBadCode)
      of 0 .. 15:
        s.lengths[s.lengthIndex] = sym.uint8
        inc s.lengthIndex
        result = bsContinue
      else:
        if sym == 16 and s.lengthIndex == 0:
          result = s.finish(isBadTable)
        else:
          s.repeatSymbol = sym
          s.phase = bpRepeat
          result = bsContinue
  else:
    discard

proc runFast(
    s: var BlockState, src: openArray[byte], dst: var openArray[byte], written: var int
) =
  if s.fixed:
    fastCodes(src, s.rd, dst, written, s.history, FixedLit, FixedDist)
  else:
    fastCodes(src, s.rd, dst, written, s.history, s.lit, s.dist)
  # Whole lookahead bytes came from this call. The careful path may fetch them
  # again, and the caller can release the buffer as soon as the call returns.
  s.rd.pos -= s.rd.cnt shr 3
  s.rd.cnt = s.rd.cnt and 7
  s.rd.buf = s.rd.buf and ((1'u64 shl s.rd.cnt) - 1)

proc readLiteralOrLength(s: var BlockState, src: openArray[byte]): Step =
  let sym =
    if s.fixed:
      FixedLit.readSymbol(s.rd, src)
    else:
      s.lit.readSymbol(s.rd, src)
  case sym
  of -1:
    result = bsNeedInput
  of 0 .. 255:
    s.pending = sym
    s.phase = bpLiteral
    result = bsContinue
  of 256:
    result = s.endBlock()
  of 257 .. 285:
    s.pending = LenBase[sym - 257].int
    s.extra = LenExtra[sym - 257].int
    s.phase = bpLengthExtra
    result = bsContinue
  else:
    result = s.finish(isBadCode)

proc readMatch(s: var BlockState, src: openArray[byte], written: int): Step =
  # If input ends during the length extras, distance symbol or distance extras,
  # the next call resumes at that field.
  var bits: int
  result = bsNeedInput
  if s.phase == bpLengthExtra and s.rd.readBits(src, s.extra, bits):
    inc s.pending, bits
    s.phase = bpDistance
  if s.phase == bpDistance:
    let sym =
      if s.fixed:
        FixedDist.readSymbol(s.rd, src)
      else:
        s.dist.readSymbol(s.rd, src)
    if sym in 0 ..< DistBase.len:
      s.distance = DistBase[sym].int
      s.extra = DistExtra[sym].int
      s.phase = bpDistanceExtra
    elif sym != -1:
      result = s.finish(isBadCode)
  if s.phase == bpDistanceExtra and s.rd.readBits(src, s.extra, bits):
    inc s.distance, bits
    if s.distance - written > s.history.len:
      result = s.finish(isBadDistance)
    else:
      s.phase = bpMatch
      result = bsContinue

proc copyLiteral(s: var BlockState, dst: var openArray[byte], written: var int): Step =
  if written < dst.len:
    dst[written] = s.pending.byte
    inc written
    s.phase = bpSymbol
    result = bsContinue
  else:
    result = s.noOutputRoom(written)

proc resumeMatch(s: var BlockState, dst: var openArray[byte], written: var int): Step =
  let n = min(s.pending, dst.len - written)
  let stop = written + n
  let fromHistory = min(n, s.distance - written)
  if fromHistory > 0:
    let start = (s.history.next - (s.distance - written)) and WindowMask
    let first = min(fromHistory, WindowSize - start)
    copyMem(addr dst[written], addr s.history.data[start], first)
    if first < fromHistory:
      copyMem(addr dst[written + first], addr s.history.data[0], fromHistory - first)
    inc written, fromHistory
  # Now any remaining match refers to the current output, including bytes the
  # match itself has written when it overlaps.
  let rest = stop - written
  if rest > 0:
    if rest <= s.distance:
      copyMem(addr dst[written], addr dst[written - s.distance], rest)
    else:
      for i in written ..< stop:
        dst[i] = dst[i - s.distance]
    written = stop
  dec s.pending, n
  if s.pending == 0:
    s.phase = bpSymbol
    result = bsContinue
  else:
    result = s.noOutputRoom(written)

proc remember(s: var BlockState, dst: openArray[byte], written: int) =
  if written >= WindowSize:
    copyMem(addr s.history.data[0], addr dst[written - WindowSize], WindowSize)
    s.history.next = 0
    s.history.len = WindowSize
  elif written > 0:
    let first = min(written, WindowSize - s.history.next)
    copyMem(addr s.history.data[s.history.next], addr dst[0], first)
    if first < written:
      copyMem(addr s.history.data[0], addr dst[first], written - first)
    s.history.next = (s.history.next + written) and WindowMask
    s.history.len = min(s.history.len + written, WindowSize)

proc decode(
    s: var BlockState, src: openArray[byte], dst: var openArray[byte], written: var int
): Step =
  var step = bsContinue
  var careful = 0 # symbols to read before retrying a stalled fast loop
  while step == bsContinue:
    case s.phase
    of bpHeader:
      step = s.readHeader(src)
    of bpStoredLength:
      step = s.readStoredLength(src)
    of bpStored:
      step = s.copyStored(src, dst, written)
    of bpHlit .. bpRepeat:
      step = s.readTables(src)
    of bpSymbol:
      if careful > 0:
        dec careful
      elif s.rd.cnt < 8 and src.len - s.rd.pos >= 8 and dst.len - written >= 258:
        let before = written
        s.runFast(src, dst, written)
        if written == before:
          careful = 31
      step = s.readLiteralOrLength(src)
    of bpLiteral:
      step = s.copyLiteral(dst, written)
    of bpLengthExtra .. bpDistanceExtra:
      step = s.readMatch(src, written)
    of bpMatch:
      step = s.resumeMatch(dst, written)
    of bpDone:
      step = bsDone
  result = step

proc resumeBlocks*(
    s: var BlockState, src: openArray[byte], dst: var openArray[byte], final = false
): BlockResult {.raises: [].} =
  ## Decodes as far as disjoint input and output buffers allow. Advance by
  ## `consumed` and retain all `written` bytes. On `fsNeedOutput`, offer fresh
  ## room and the unconsumed suffix with the same `final` flag. On `fsNeedInput`,
  ## offer more bytes or signal `final` with empty input. A finished raw stream
  ## leaves any suffix unaccepted. Further calls return zero deltas.
  let room = min(dst.len.int64, s.limit - s.total).int
  # An empty destination may have no storage; a view of it adds zero to null.
  let step =
    if unlikely(room == 0):
      var none: array[0, byte]
      s.decode(src, none, result.written)
    else:
      s.decode(src, dst.toOpenArray(0, room - 1), result.written)
  if step == bsNeedInput and final:
    discard s.finish(isTruncated)
  result.stop =
    if s.phase == bpDone:
      fsDone
    elif step == bsNeedInput:
      fsNeedInput
    else:
      fsNeedOutput
  result.status = s.status
  s.remember(dst, result.written)
  s.total += result.written.int64
  result.total = s.total
  result.consumed = s.rd.pos
  s.accepted += min(result.consumed.int64, int64.high - s.accepted)
  result.used = s.accepted - (s.rd.cnt shr 3).int64
  s.rd.pos = 0
