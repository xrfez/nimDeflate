## Compresses raw Deflate streams a buffer at a time.
##
## `private/deflatekernel` finds the matches and writes the blocks, as it does for
## `deflate`. The calls here decide when it may go on: the kernel sees only the input
## that has come so far, and must make the choices it would make with all of it.

import std/importutils
import ./huffman
import ./pieces
import ./private/deflatekernel

const
  # The open block may still go out stored, so up to 65,534 of its bytes are held.
  # With a window in front or `LookAhead` bytes behind, that leaves at least a
  # window to drop when the buffer is full.
  BufferSize = 4 * Window
  # A step of `tokenize` reads up to 513 bytes from its start. It may start only with
  # one byte more in the buffer: that byte tells that the block is not the last.
  LookAhead = 513
  # A finished block is never larger than its bytes stored: a header of 5 bytes and
  # at most 65,535 bytes. The rest is for bits left over from the block before.
  BlockRoom = StoredSize + 16

type Deflater* = object
  ## Compresses one stream a buffer at a time, for input or output that does not fit in
  ## memory. The value is under 3 KB; from the first `feed` it also holds about 560 KB
  ## on the heap (200 KB at level 0). Assignment copies all of it. A default value
  ## writes raw Deflate at level 0.
  level: int
  buffer: seq[byte] # positions, here and in `history`, count from its start
  filled: int # bytes of `buffer` that hold input
  start: int # where the open block begins; negative once that byte was dropped
  tokens: Tokens # of the open block; not used at level 0
  history: History[int32]
  writer: BitWriter
  finished: seq[byte] # one block that waits for room in `dst`
  handedOver: int # bytes of `finished` the caller has
  ending: bool # all input is in `buffer`
  done: bool # the last block is in `finished`
  used, total: int64

proc initDeflater*(
    format: DeflateFormat, level: range[0 .. 9] = 6
): Deflater {.raises: [].} =
  ## Starts a stream with the levels of `deflate`. `format` must be `dfRaw`. Allocates
  ## nothing; the first `feed` does. For another stream assign a new value.
  doAssert format == dfRaw, "Deflater writes raw Deflate only"
  result = Deflater(level: level)

proc allocate(s: var Deflater) =
  s.buffer = newSeq[byte](BufferSize)
  s.finished = newSeqOfCap[byte](BlockRoom)
  if s.level != 0:
    s.history = initHistory[int32](BufferSize, s.level)
    s.tokens = initTokens(0, BufferSize)

proc slide(s: var Deflater) =
  ## Drops the input that no match and no stored block can need, in whole windows as
  ## `rebase` asks. Called when `buffer` is full and holds no complete block, so at
  ## least one window goes.
  var keep = s.start
  if s.level != 0:
    let next = s.tokens.stop
    keep = next - Window
    # From `StoredSize` bytes on, any block is cheaper compressed than stored.
    if next - s.start < StoredSize:
      keep = min(keep, s.start)
  let shift = keep div Window * Window
  moveMem(addr s.buffer[0], addr s.buffer[shift], s.filled - shift)
  s.filled -= shift
  s.start -= shift
  if s.level != 0:
    s.tokens.stop -= shift
    s.history.rebase(shift)

proc take(s: var Deflater, src: openArray[byte], pos: var int): bool =
  ## Moves input from `src[pos]` on into `buffer`. False when none is left.
  result = pos < src.len
  if result:
    if s.filled == s.buffer.len:
      s.slide()
    let n = min(src.len - pos, s.buffer.len - s.filled)
    copyMem(addr s.buffer[s.filled], addr src[pos], n)
    s.filled += n
    s.used += n
    pos += n

proc findBlockEnd(s: var Deflater, stop: var int): bool =
  ## Finds where the open block ends. False when that takes more input.
  if s.level == 0:
    # One byte past a full block tells that it is not the last.
    let held = s.filled - s.start
    result = s.ending or held > StoredSize
    stop = s.start + min(held, StoredSize)
  else:
    let bound =
      if s.ending:
        s.filled
      else:
        s.filled - LookAhead
    s.history.tokenize(s.tokens, s.buffer.toOpenArray(0, s.filled - 1), bound, s.level)
    stop = s.tokens.stop
    result = s.tokens.isFull or (s.ending and stop == s.filled)

proc finishBlock(s: var Deflater): bool =
  ## Writes the open block to `finished` and opens the next one. False when the end of
  ## the block is not known yet.
  var stop = 0
  result = s.findBlockEnd(stop)
  if result:
    # Until the end is known a block stops short of the last byte held.
    s.done = stop == s.filled
    s.writer.put(s.finished, ord(s.done), 1)
    if s.level == 0:
      s.writer.store(s.finished, s.buffer, s.start, stop)
    else:
      s.writer.compress(s.finished, s.buffer, s.start, s.tokens)
      s.tokens = initTokens(stop, BufferSize)
    s.start = stop
    if s.done:
      s.writer.align(s.finished)

proc handOver(s: var Deflater, dst: var openArray[byte], written: var int): bool =
  ## Copies from `finished` to `dst[written]` on. False when some of it is left.
  let n = min(s.finished.len - s.handedOver, dst.len - written)
  if n > 0:
    copyMem(addr dst[written], addr s.finished[s.handedOver], n)
    s.handedOver += n
    s.total += n
    written += n
  result = s.handedOver == s.finished.len
  if result:
    s.finished.setLen(0)
    s.handedOver = 0

proc feed*(
    s: var Deflater, src: openArray[byte], dst: var openArray[byte], final = false
): FeedResult {.raises: [].} =
  ## Takes input from `src` and writes compressed bytes to the start of `dst`, as far as
  ## both allow. `src` and `dst` must not overlap. Advance by `consumed` and take
  ## `written` bytes on every return. On `fsNeedInput` all of `src` was taken: offer
  ## more, or say `final` with the last input or with none. On `fsNeedOutput` offer
  ## fresh room and the unconsumed suffix. On `fsDone` the stream is complete, `ok` is
  ## true, `used` counts the input in it and `total` the bytes written.
  ##
  ## Once `final` came and all of that call's input was taken the stream is ending:
  ## later input is not taken. After `fsDone` every call gives `fsDone` and takes and
  ## writes nothing. Output comes a block at a time, the first after 17 KB to 4 MiB of
  ## input. The bytes are those of `deflateRaw` for the same input and level, however
  ## it is cut. No input makes it fail.
  if s.buffer.len == 0:
    s.allocate()
  var pos, written = 0
  var state = fsNeedInput
  var going = true
  while going:
    if final and pos == src.len:
      s.ending = true
    if not s.handOver(dst, written):
      state = fsNeedOutput
      going = false
    elif s.done:
      state = fsDone
      going = false
    elif not s.finishBlock():
      going = s.take(src, pos)
  privateAccess(FeedResult)
  # `$` prints `outcome`; its enum default is `isOk`, which a pause is not.
  result = FeedResult(
    state: state,
    outcome: if state == fsDone: isOk else: isTruncated,
    consumed: pos,
    written: written,
    used: s.used,
    total: s.total,
  )
