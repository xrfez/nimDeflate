## Compresses raw Deflate, zlib and gzip streams a buffer at a time.
##
## `private/deflatekernel` finds the matches and writes the blocks, as it does for
## `deflate`. The calls here decide when it may go on: the kernel sees only the input
## that has come so far, and must make the choices it would make with all of it.

from ./adler32 import adler32Update
from ./crc32 import crc32Update
from ./deflate import checkLevel, deflate, gzip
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
  # the trailer, at most 8 bytes, the marker of a flush, at most 5, or the 8 bytes that
  # the last store of a compressed block takes.
  BlockRoom = StoredSize + 16
  # The headers of the whole-buffer calls. Only the one of zlib tells the level.
  ZlibHeaders = block:
    var headers: array[10, array[2, byte]]
    for level in 0 .. 9:
      let stream = deflate([], level)
      headers[level] = [stream[0], stream[1]]
    headers
  GzipHeader = gzip([], 0)[0 ..< 10]
  DefaultLevel = 6 # also in the signature of `initDeflater`, where the API page shows it

type Deflater* = object
  ## Compresses one stream a buffer at a time, for input or output that does not fit in
  ## memory. The value is under 3 KB; from the first `feed` or `flush` it also holds
  ## about 560 KB on the heap (200 KB at level 0). Assignment copies all of it, but with
  ## `--mm:refc` a `let` from a variable shares the sequences: use a `var`. A default
  ## value does what `initDeflater(dfRaw)` does.
  format: DeflateFormat
  # The level `xor` `DefaultLevel`, read by `level`. Some default values are zeros,
  # whatever default a field declares, so zero has to mean level 6. A difference would
  # do that too, but its overflow checks cost instructions.
  levelBits: int
  buffer: seq[byte] # positions, here and in `history`, count from its start
  filled: int # bytes of `buffer` that hold input
  start: int # where the open block begins; negative once that byte was dropped
  tokens: Tokens # of the open block; not used at level 0
  history: History[int32]
  writer: BitWriter
  finished: seq[byte] # the header, or one block, that waits for room in `dst`
  handedOver: int # bytes of `finished` the caller has
  flushing: bool # what `buffer` holds is to go out, and the marker is not written yet
  ending: bool # all input is in `buffer`
  done: bool # the last block and the trailer are in `finished`
  checksum: uint32 # of the input so far; not used for raw Deflate
  used, total: int64

proc level(s: Deflater): int {.inline.} =
  s.levelBits xor DefaultLevel

proc initDeflater*(
    format: DeflateFormat, level: range[0 .. 9] = 6
): Deflater {.raises: [].} =
  ## Starts a stream in `format`, with the levels of `deflate`. Allocates nothing; the
  ## first `feed` or `flush` does. For another stream assign a new value. A `level` that is
  ## not 0 to 9 stops the program as in `deflate`.
  result = Deflater(format: format)
  # Adler-32 starts at 1, CRC-32 at 0.
  if format == dfZlib:
    result.checksum = 1
  # The level is set only once it is checked: `result` may be the caller's variable, which
  # keeps what is in it when the `RangeDefect` is caught. A check before `result` has a
  # value would make the C compiler clear all of it twice.
  checkLevel(level)
  result.levelBits = level xor DefaultLevel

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
  # After a flush at level 0 nothing is left to keep, and `shift` is the whole buffer.
  if shift < s.filled:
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
  let endsHere = s.ending or s.flushing
  if s.level == 0:
    # One byte past a full block tells that it is not the last.
    let held = s.filled - s.start
    result = endsHere or held > StoredSize
    stop = s.start + min(held, StoredSize)
  else:
    let bound =
      if endsHere:
        s.filled
      else:
        s.filled - LookAhead
    s.history.tokenize(s.tokens, s.buffer.toOpenArray(0, s.filled - 1), bound, s.level)
    stop = s.tokens.stop
    result = s.tokens.isFull or (endsHere and stop == s.filled)

proc addMarker(s: var Deflater) =
  ## Writes an empty stored block. It ends on a whole byte, so that a reader can decode
  ## everything before it.
  s.writer.put(s.finished, 0, 1)
  s.writer.store(s.finished, s.buffer, s.start, s.start)

proc finishBlock(s: var Deflater): bool =
  ## Writes the open block to `finished` and opens the next one. After the last one
  ## comes the trailer, after the last one of a flush its marker. False when the end of
  ## the block is not known yet.
  var stop = 0
  result = s.findBlockEnd(stop)
  if result:
    # Only at the end of the input or in a flush does a block reach the last byte held.
    let holdsAll = stop == s.filled
    # A flush under way when the end came is finished first, as if it had had the room.
    s.done = holdsAll and not s.flushing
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
    elif holdsAll:
      s.addMarker()
      s.flushing = false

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
  ## 17 KB to 4.3 MB of input; `flush` gets it out sooner. Without a `flush` the bytes
  ## are those of `deflateRaw`, `deflate` or `gzip` for the same input and level, however
  ## it is cut. No input makes it fail.
  ##
  ## While a `flush` still needs room, `feed` first writes the rest of that flush and
  ## takes input only then.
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

proc flush*(s: var Deflater, dst: var openArray[byte]): FeedResult {.raises: [].} =
  ## Writes all input taken so far in a form the reader can decode at once. Meant for a
  ## connection whose other side waits for it: `feed` alone may hold megabytes back.
  ## Ends the open block and adds an empty stored one, so that the output ends in
  ## `00 00 FF FF`, like zlib's `Z_SYNC_FLUSH`. Later matches still reach back over it.
  ##
  ## Take `written` bytes from the start of `dst` on every return. On `fsNeedOutput` call
  ## again with fresh room, which goes on with the same flush. On `fsNeedInput` it is
  ## through. With no input since the last flush, or since the start, it writes nothing
  ## but a header that is not out yet. Once the stream is ending it adds no flush and
  ## does what `feed` does then: it writes the rest, up to `fsDone`.
  ##
  ## Each flush makes the stream larger. On 1.3 MB of source text at level 6 it was 0.4%
  ## with one every 16 KB, 3% every 4 KB, 12% every 1 KB and 44% every 100 bytes. The
  ## bytes then differ from those of the whole-buffer calls, and depend only on the
  ## input, the level, the format and the places of the flushes.
  # The open block is empty only before any input and right after a flush, also when its
  # start lies below zero.
  if not s.ending and s.start < s.filled:
    s.flushing = true
  result = s.feed([], dst)
