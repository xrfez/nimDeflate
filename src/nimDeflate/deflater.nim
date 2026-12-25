## Compresses raw Deflate, zlib and gzip streams a buffer at a time.
##
## `private/deflatekernel` finds the matches and writes the blocks, as it does for
## `deflate`. The calls here decide when it may go on: the kernel sees only the input
## that has come so far, and must make the choices it would make with all of it.

from ./adler32 import adler32Update
from ./crc32 import crc32Update
from ./deflate import deflate, gzip
import ./huffman
import ./pieces
import ./private/deflatekernel

const
  # A step of `tokenize` reads up to 513 bytes from its start. It may start only with
  # one byte more in the buffer: that byte tells that the block is not the last.
  LookAhead = 513
  # The open block may still go out stored, so up to 65,534 of its bytes are held.
  # With a window in front or `LookAhead` bytes behind, that leaves at least a
  # window to drop when the buffer is full. The assertion below checks that.
  BufferSize = 4 * Window

static:
  doAssert BufferSize - LookAhead - (StoredSize - 1) >= Window

const
  # A finished block is never larger than its bytes stored: a header of 5 bytes and
  # at most 65,535 bytes. The rest is for bits left over from the block before and for
  # the trailer, at most 8 bytes.
  BlockRoom = StoredSize + 16
  # The headers of the whole-buffer calls. Only the one of zlib tells the level.
  ZlibHeaders = block:
    var headers: array[10, array[2, byte]]
    for level in 0 .. 9:
      let stream = deflate([], level)
      headers[level] = [stream[0], stream[1]]
    headers
  GzipHeader = gzip([], 0)[0 ..< 10]

type Deflater* = object
  ## Compresses one stream a buffer at a time, for input or output that does not fit in
  ## memory. The value is under 3 KB; from the first `feed` it also holds about 560 KB
  ## on the heap (200 KB at level 0). Assignment copies all of it. A default value
  ## writes raw Deflate at level 0.
  format: DeflateFormat
  level: int
  buffer: seq[byte] # positions, here and in `history`, count from its start
  filled: int # bytes of `buffer` that hold input
  start: int # where the open block begins; negative once that byte was dropped
  tokens: Tokens # of the open block; not used at level 0
  history: History[int32]
  writer: BitWriter
  finished: seq[byte] # the header, or one block, that waits for room in `dst`
  handedOver: int # bytes of `finished` the caller has
  ending: bool # all input is in `buffer`
  done: bool # the last block and the trailer are in `finished`
  checksum: uint32 # of the input so far; not used for raw Deflate
  used, total: int64

proc initDeflater*(
    format: DeflateFormat, level: range[0 .. 9] = 6
): Deflater {.raises: [].} =
  ## Starts a stream in `format`, with the levels of `deflate`. Allocates nothing; the
  ## first `feed` does. For another stream assign a new value.
  result = Deflater(format: format, level: level)
  # Adler-32 starts at 1, CRC-32 at 0.
  if format == dfZlib:
    result.checksum = 1

proc allocate(s: var Deflater) =
  s.buffer = newSeq[byte](BufferSize)
  s.finished = newSeqOfCap[byte](BlockRoom)
  if s.level != 0:
    s.history = initHistory[int32](BufferSize, s.level)
    s.tokens = initTokens(0, BufferSize)

proc addHeader(s: var Deflater) =
  case s.format
  of dfRaw:
    discard
  of dfZlib:
    s.finished.add ZlibHeaders[s.level]
  of dfGzip:
    s.finished.add GzipHeader

proc addTrailer(s: var Deflater) =
  case s.format
  of dfRaw:
    discard
  of dfZlib:
    for shift in countdown(24, 0, 8):
      s.finished.addByte byte((s.checksum shr shift) and 255)
  of dfGzip:
    # ISIZE stores the input length modulo 2^32.
    for value in [s.checksum, uint32(s.used)]:
      for shift in countup(0, 24, 8):
        s.finished.addByte byte((value shr shift) and 255)

proc slide(s: var Deflater) =
  ## Drops the input that no match and no stored block can need, in whole windows as
  ## `rebase` asks. Called when `buffer` is full and holds no complete block, so at
  ## least one window goes.
  var keep = s.start
  if s.level != 0:
    let next = s.tokens.stop
    keep = next - Window
    # From `StoredSize` bytes on, any block is cheaper compressed than stored. No block
    # of more than 32,768 bytes is ever stored, in fact, so its bytes are still held
    # without this line. It keeps `start >= 0` for `store` without leaning on that proof.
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
  ## Moves input from `src[pos]` on into `buffer` and adds it to the checksum. False
  ## when none is left.
  result = pos < src.len
  if result:
    if s.filled == s.buffer.len:
      s.slide()
    let n = min(src.len - pos, s.buffer.len - s.filled)
    copyMem(addr s.buffer[s.filled], addr src[pos], n)
    case s.format
    of dfRaw:
      discard
    of dfZlib:
      s.checksum = adler32Update(src.toOpenArray(pos, pos + n - 1), s.checksum)
    of dfGzip:
      s.checksum = crc32Update(src.toOpenArray(pos, pos + n - 1), s.checksum)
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
  ## Writes the open block to `finished` and opens the next one. After the last one
  ## comes the trailer. False when the end of the block is not known yet.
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
      s.addTrailer()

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
  ## fresh room and the unconsumed suffix. On `fsDone` the stream is complete with its
  ## checksum, `ok` is true, `used` counts the input in it and `total` the bytes written.
  ##
  ## Once `final` came and all of that call's input was taken the stream is ending:
  ## later input is not taken. After `fsDone` every call gives `fsDone` and takes and
  ## writes nothing. The header comes at once, then a block at a time, the first after
  ## 17 KB to 4.3 MB of input. The bytes are those of `deflateRaw`, `deflate` or `gzip`
  ## for the same input and level, however it is cut. No input makes it fail.
  if s.buffer.len == 0:
    s.allocate()
    s.addHeader()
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
  result = initFeedResult(state, isOk, pos, written, s.used, s.total)
