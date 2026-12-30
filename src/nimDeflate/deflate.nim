## Encodes byte arrays as zlib, raw Deflate, and gzip streams.
##
## `private/deflatekernel` finds the matches and writes the blocks. The calls here
## run it over the whole input, one block after another, and add the headers and
## checksums.

from ./adler32 import adler32
from ./crc32 import crc32
import ./huffman
import ./private/deflatekernel

const
  # FCHECK and FLEVEL for CMF 0x78 (32 KiB window, no dictionary).
  Flags = [1, 1, 94, 94, 94, 94, 156, 218, 218, 218]
  # Clearing a table of 32,768 entries is most of what an input of 128 bytes costs, and
  # entries of 16 bits instead of 32 halve it. An entry is a position plus one, and only a
  # position with three bytes ahead is stored, so the largest one is `src.len - 2`.
  ShortInput = 65_536 ## longest input whose positions are kept in 16 bits

# No build would notice a larger entry: a conversion to `uint16` drops the high bits.
static:
  doAssert ShortInput - 2 <= high(uint16).int

proc stopAtLevel(level: int) {.noinline, noreturn.} =
  raise newException(RangeDefect, "level is " & $level & ", not 0 to 9")

proc checkLevel*(level: range[0 .. 9]) {.inline.} =
  ## Stops the program with a `RangeDefect` when `level` is not 0 to 9. Every call that
  ## compresses asks here before it allocates or writes anything: Nim runs no destructors on a
  ## defect's way through a proc that is `raises: []`, so what the call holds by then would
  ## be leaked when a program catches it. The range type alone does not do it: without range
  ## checks, as with `-d:danger`, an `int` of any value becomes a `level`.
  # As an `int`, so that no compiler can take the answer from the type.
  let value = int(level)
  if value < 0 or value > 9:
    stopAtLevel(value)

proc encodeBlocks[T; D: string | seq[byte]](
    dst: var D, src: openArray[byte], level: range[0 .. 9]
) =
  var w = BitWriter()
  var history = History[T]()
  if level != 0:
    history = initHistory[T](src.len, level)
  var start = 0
  while true:
    var stop: int
    if level == 0:
      stop = start + min(StoredSize, src.len - start)
      w.put(dst, ord(stop == src.len), 1)
      w.store(dst, src, start, stop)
    else:
      var tokens = initTokens(start, src.len - start)
      history.tokenize(tokens, src, src.len, level)
      stop = tokens.stop
      w.put(dst, ord(stop == src.len), 1)
      w.compress(dst, src, start, tokens)
    if stop == src.len:
      break
    start = stop
  w.align(dst)

func needsWidePositions(size: int): bool {.inline.} =
  # One-based positions count from the start of the entire input.
  size > high(int32)

func sharesStorage(src: openArray[byte], dst: string | seq[byte]): bool {.inline.} =
  ## Whether `src` begins among the elements of `dst`. Growing `dst` can move them,
  ## and `src` would then read freed memory.
  result = false
  when nimvm:
    # A view shares storage in a `const` too, where no address can tell.
    result = true
  else:
    if src.len > 0 and dst.len > 0:
      # An address below that of `dst` wraps round to a large offset.
      let offset = cast[uint](addr src[0]) - cast[uint](addr dst[0])
      result = offset < uint(dst.len)

proc appendBlocks(
    dst: var (string | seq[byte]), src: openArray[byte], level: range[0 .. 9]
) =
  if src.len <= ShortInput:
    encodeBlocks[uint16, typeof(dst)](dst, src, level)
  elif needsWidePositions(src.len):
    encodeBlocks[int, typeof(dst)](dst, src, level)
  else:
    encodeBlocks[int32, typeof(dst)](dst, src, level)

proc appendZlib(
    dst: var (string | seq[byte]), src: openArray[byte], level: range[0 .. 9]
) =
  dst.addByte 0x78
  dst.addByte byte(Flags[level])
  appendBlocks(dst, src, level)
  let checksum = adler32(src)
  for shift in countdown(24, 0, 8):
    dst.addByte byte((checksum shr shift) and 255)

proc appendGzip(
    dst: var (string | seq[byte]), src: openArray[byte], level: range[0 .. 9]
) =
  const Header = [0x1f'u8, 0x8b, 8, 0, 0, 0, 0, 0, 0, 255]
  for b in Header:
    dst.addByte b
  appendBlocks(dst, src, level)
  # ISIZE stores the input length modulo 2^32.
  for value in [crc32(src), uint32(src.len)]:
    for shift in countup(0, 24, 8):
      dst.addByte byte((value shr shift) and 255)

proc addDeflateRaw*(
    dst: var (string | seq[byte]), src: openArray[byte], level: range[0 .. 9] = 6
) {.raises: [].} =
  ## Appends a raw Deflate stream (RFC 1951) for `src` to `dst` and pads it to
  ## a byte boundary. Uses the same levels as `deflate`. `src` may be `dst` or a
  ## slice of it. Its bytes as they were at the call are then copied first.
  checkLevel(level)
  if src.sharesStorage(dst):
    appendBlocks(dst, @src, level)
  else:
    appendBlocks(dst, src, level)

proc addDeflate*(
    dst: var (string | seq[byte]), src: openArray[byte], level: range[0 .. 9] = 6
) {.raises: [].} =
  ## Appends a zlib stream for `src` to `dst`, with the same levels as `deflate`.
  ## `src` may be `dst` or a slice of it, as with `addDeflateRaw`.
  checkLevel(level)
  if src.sharesStorage(dst):
    appendZlib(dst, @src, level)
  else:
    appendZlib(dst, src, level)

proc addGzip*(
    dst: var (string | seq[byte]), src: openArray[byte], level: range[0 .. 9] = 6
) {.raises: [].} =
  ## Appends one gzip member (RFC 1952) to `dst`, using the levels of `deflate`.
  ## `src` may be `dst` or a slice of it, as with `addDeflateRaw`.
  checkLevel(level)
  if src.sharesStorage(dst):
    appendGzip(dst, @src, level)
  else:
    appendGzip(dst, src, level)

proc deflate*(
    src: openArray[byte], level: range[0 .. 9] = 6
): seq[byte] {.raises: [].} =
  ## Encodes `src` as a deterministic zlib stream (RFC 1950 and 1951).
  ## Level 0 stores bytes verbatim. Levels 1 through 9 search progressively
  ## more of the 32 KiB history for matches. More search usually, not always,
  ## gives smaller output. Beyond the six zlib wrapper bytes, worst-case
  ## growth is five bytes per 16,383 input bytes (65,535 at level 0),
  ## rounding up to at least one block. A `level` that is not 0 to 9 stops the program
  ## with a `RangeDefect` in every build, before anything is written.
  checkLevel(level)
  result = newSeqOfCap[byte](min(src.len, StoredSize) + 2 + BlockExtra)
  appendZlib(result, src, level)

proc deflateRaw*(
    src: openArray[byte], level: range[0 .. 9] = 6
): seq[byte] {.raises: [].} =
  ## Encodes `src` as a raw Deflate stream (RFC 1951) ending at a byte boundary.
  ## Uses the same levels as `deflate`.
  checkLevel(level)
  result = newSeqOfCap[byte](min(src.len, StoredSize) + BlockExtra)
  appendBlocks(result, src, level)

proc gzip*(src: openArray[byte], level: range[0 .. 9] = 6): seq[byte] {.raises: [].} =
  ## Encodes `src` as one deterministic gzip member with no filename or timestamp.
  ## Uses the same levels as `deflate`.
  checkLevel(level)
  result = newSeqOfCap[byte](min(src.len, StoredSize) + 10 + BlockExtra)
  appendGzip(result, src, level)

proc useBothTargets() {.used.} =
  # Never called. Nim compiles a generic call once for each type of `dst`, with the names
  # known where it is first used. That is here, not in a program, whose own `add` or `len`
  # the calls above would otherwise take.
  template useAll(dst: typed) =
    addDeflateRaw(dst, [])
    addDeflate(dst, [])
    addGzip(dst, [])

  var text = ""
  var data: seq[byte] = @[]
  useAll(text)
  useAll(data)
