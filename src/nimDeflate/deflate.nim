## Encodes byte arrays as zlib, raw Deflate, and gzip streams.
##
## Input is cut into blocks. Each becomes tokens: a literal byte, or a match
## (copy `length` bytes from `distance` back). A token with `distance` 0 is a
## literal; a match has `symbol` 257 or above. Symbols 0..255 are bytes, 256
## ends the block, 257.. are length classes; distances have their own code.
## Extra bits pick the exact value in a class. A block is written in the
## cheapest of three forms: stored, fixed codes, or codes fitted to it, whose
## widths go first, run-length packed and Huffman-coded themselves
## (`DynamicHeader`).

from std/bitops import countTrailingZeroBits, fastLog2
from std/endians import littleEndian64
from std/math import nextPowerOfTwo
from ./adler32 import adler32
from ./crc32 import crc32
import ./huffman

const
  Window = 32768
  StoredSize = 65535
  MaxMatch = 258
  # A block ends at this many tokens, plus any literals and match already
  # being emitted by one lazy search.
  BlockTokens = 16383
  # Levels 4 to 9 take a three-byte match only within this distance, zlib's
  # own cutoff, whatever the data. Levels 1 to 3 take one at any distance, as
  # zlib does: with a limit at those levels small and noisy images grow.
  ThreeByteReach = 4096
  # Maximum number of candidates to examine in the hash chain at each level.
  SearchDepth = [0, 4, 8, 16, 32, 64, 128, 256, 1024, 4096]
  # Try the next byte only when the current match is shorter than this limit.
  # Zero means no second search, and no limit on three-byte matches either.
  LazyLimit = [0, 0, 0, 0, 4, 8, 16, 32, 128, 258]
  # Quartering the next search after a good match trades some longer matches
  # for speed. Levels 4 and 5 only search again after shorter matches.
  # Levels 8 and 9 keep the full depth for smaller output.
  GoodMatch = 8
  QuickLevel = 7 ## highest level that shortens the second match search
  # A long match a short distance back is a run: the same few bytes over and
  # over. Levels 1 to 3 index only its last bytes. Indexing the rest took most
  # of the time on zeros. zlib's fast levels leave out the inside of any match
  # past 4 to 6 bytes, but that loses the repeats of text and records and makes
  # them larger.
  # LongRun is the length a match must pass for that. A lower one saves time on
  # shorter runs, but a later search can miss a longer match that starts inside
  # one. Of the kinds in bench/sizecorpus.py only the flat drawings lose by it, at
  # level 3: with 64 they are 0.8% larger than with 192, and still 15% smaller than
  # zlib's. With 32 they would be 1.5% larger than with 192.
  FastLevel = 3 ## highest level that indexes only the end of a long run
  LongRun = 64 ## longest match that is always indexed whole
  RunEnd = 32 ## bytes indexed at the end of a longer run
  # A triple that starts at one of the last two of those bytes reaches past the
  # run. The 30 before them start every triple of a run whose period is at most 30.
  MaxPeriod = RunEnd - 2 ## farthest distance of a match that counts as a run
  # FCHECK and FLEVEL for CMF 0x78 (32 KiB window, no dictionary).
  Flags = [1, 1, 94, 94, 94, 94, 156, 218, 218, 218]

  LenBase = [
    3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99,
    115, 131, 163, 195, 227, 258,
  ]
  LenExtra = [
    0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5,
    0,
  ]
  DistBase = [
    1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025,
    1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577,
  ]
  DistExtra = [
    0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11,
    12, 12, 13, 13,
  ]

type
  History[T] = object
    # Each bucket points to the newest position with that three-byte hash.
    # A ring of back links keeps the chains across blocks. Positions are
    # one-based so zero ends a chain. `indexed` is the next byte to insert.
    # `tokenize` moves it past bytes it leaves out. Their ring slots keep old
    # links, which no search reads: only inserted positions are ever linked.
    heads, previous: seq[T]
    indexed: int
    reach: int # farthest distance of a three-byte match, fixed by the level

  Match = object
    # Length 1 asks the caller to emit a literal. For a match, distance
    # counts bytes back from the position being encoded.
    length, distance: int

  Token = object
    symbol, distance: uint16
    lengthExtra, distSymbol: uint8

  Tokens = object
    items: seq[Token]
    stop: int ## first source byte after these tokens
    symbolCounts: array[286, int] ## bytes, the end mark (256) and length classes
    distances: array[30, int]
    extraBits: int

func lengthSymbols(): array[MaxMatch + 1, int] =
  result = default(typeof(result))
  for i, base in LenBase:
    for n in base .. min(MaxMatch, base + (1 shl LenExtra[i]) - 1):
      result[n] = i

const LengthSymbol = lengthSymbols()

# Each fixed-code token costs at most 31 bits (8 for length, 5 for distance,
# and up to 5 + 13 extra bits). Even with MaxMatch extra tokens from a lazy
# search and the 7-bit end mark, this is cheaper than storing StoredSize bytes.
# A longer block therefore always has a compressed form cheaper than stored.
static:
  doAssert 31 * (BlockTokens + MaxMatch) + 7 <= 8 * StoredSize

# The bytes indexed at a run's end start after the run's first byte, so `indexed`
# never moves back.
static:
  doAssert LongRun >= RunEnd

func distanceSymbol(d: int): int {.inline.} =
  # Two symbols per extra bit count, selected by the next most significant bit.
  let extra = fastLog2((d - 1) or 2) - 1
  result = 2 * extra + ((d - 1) shr extra)

func initHistory[T](size, level: int): History[T] =
  # Short inputs fit without wrapping. Longer ones retain the full window.
  let capacity = nextPowerOfTwo(min(size, Window))
  result = History[T](
    heads: newSeq[T](Window),
    previous: newSeq[T](capacity),
    reach: if LazyLimit[level] == 0: Window else: ThreeByteReach,
  )

func bucket(src: openArray[byte], pos: int): int {.inline.} =
  let key =
    (src[pos].uint32 shl 16) or (src[pos + 1].uint32 shl 8) or src[pos + 2].uint32
  result = int((key * 0x9E3779B1'u32) shr 17)

proc matchLength(src: openArray[byte], candidate, pos, limit: int): int {.inline.} =
  # The caller limits the later position to the source end. Since candidate
  # precedes pos, the same check keeps both loads inside src.
  result = 0
  while result <= limit - 8:
    var left, right: uint64
    copyMem(addr left, addr src[candidate + result], 8)
    copyMem(addr right, addr src[pos + result], 8)
    let difference = left xor right
    if difference != 0:
      var ordered: uint64
      # The swap (nothing on a little-endian machine) puts the first byte of
      # the source into the low bits, so the trailing zero bits divided by
      # eight count the equal bytes before the first difference; without it a
      # big-endian machine would count from the wrong end.
      littleEndian64(addr ordered, addr difference)
      return result + (countTrailingZeroBits(ordered) shr 3)
    result += 8
  while result < limit and src[candidate + result] == src[pos + result]:
    inc result

proc longest[T](h: var History[T], src: openArray[byte], pos, depth: int): Match =
  result = Match(length: 1)
  let limit = min(MaxMatch, src.len - pos)
  if limit >= 3:
    # Index skipped bytes only when the next search needs them. This also
    # inserts triples that straddle a block boundary.
    # The ring length is a power of two, so `and mask` wraps an index.
    let mask = h.previous.len - 1
    while h.indexed < pos:
      let key = bucket(src, h.indexed)
      h.previous[h.indexed and mask] = h.heads[key]
      inc h.indexed
      h.heads[key] = T(h.indexed)

    var candidate = h.heads[bucket(src, pos)].int - 1
    let oldest = max(0, pos - Window)
    var best = 2 # Shorter matches have no length symbol.
    for attempt in 0 ..< depth:
      if candidate < oldest:
        break
      # A longer match must agree at the first byte beyond the best so far.
      if src[candidate + best] == src[pos + best]:
        let n = matchLength(src, candidate, pos, limit)
        if n > best:
          best = n
          result = Match(length: n, distance: pos - candidate)
          if n == limit:
            break
      candidate = h.previous[candidate and mask].int - 1
    if result.length == 3 and result.distance > h.reach:
      result = Match(length: 1)

proc addLiteral(tokens: var Tokens, value: byte) {.inline.} =
  tokens.items.add Token(symbol: value)
  inc tokens.symbolCounts[value]

proc addMatch(tokens: var Tokens, m: Match) =
  let length = LengthSymbol[m.length]
  let distance = distanceSymbol(m.distance)
  inc tokens.symbolCounts[257 + length]
  inc tokens.distances[distance]
  tokens.extraBits += LenExtra[length] + DistExtra[distance]
  tokens.items.add Token(
    symbol: uint16(257 + length),
    distance: uint16(m.distance),
    lengthExtra: uint8(m.length - LenBase[length]),
    distSymbol: uint8(distance),
  )

proc tokenize[T](h: var History[T], src: openArray[byte], start, level: int): Tokens =
  let room = min(BlockTokens + MaxMatch, src.len - start)
  result = Tokens(items: newSeqOfCap[Token](room))
  result.symbolCounts[256] = 1 # end of block
  var pos = start
  while pos < src.len and result.items.len < BlockTokens:
    var best = h.longest(src, pos, SearchDepth[level])
    # Emit one literal when waiting buys a longer match at the next byte.
    while best.length > 1 and best.length < LazyLimit[level]:
      let depth =
        if level <= QuickLevel and best.length >= GoodMatch:
          SearchDepth[level] div 4
        else:
          SearchDepth[level]
      let next = h.longest(src, pos + 1, depth)
      if next.length <= best.length:
        break
      result.addLiteral(src[pos])
      inc pos
      best = next
    if best.length == 1:
      result.addLiteral(src[pos])
    else:
      result.addMatch(best)
      if level <= FastLevel and best.length > LongRun and best.distance <= MaxPeriod:
        h.indexed = pos + best.length - RunEnd
    pos += best.length
  result.stop = pos

func cost(tokens: Tokens, lit, dist: openArray[Code]): int =
  ## Bit cost of these tokens under `lit` and `dist`, extra bits included.
  result = tokens.extraBits
  for i, n in tokens.symbolCounts:
    result += n * lit[i].width
  for i, n in tokens.distances:
    result += n * dist[i].width

proc writeTokens(
    w: var BitWriter,
    dst: var (string | seq[byte]),
    tokens: Tokens,
    lit, dist: openArray[Code],
) =
  for t in tokens.items:
    w.put(dst, lit[t.symbol])
    if t.distance != 0:
      w.put(dst, t.lengthExtra.int, LenExtra[t.symbol.int - 257])
      w.put(dst, dist[t.distSymbol])
      w.put(dst, t.distance.int - DistBase[t.distSymbol], DistExtra[t.distSymbol])
  w.put(dst, lit[256])

proc store(
    w: var BitWriter,
    dst: var (string | seq[byte]),
    src: openArray[byte],
    start, stop: int,
) =
  w.put(dst, 0, 2)
  w.align(dst)
  let length = stop - start
  w.put(dst, length, 16)
  w.put(dst, length xor 65535, 16)
  for i in start ..< stop:
    dst.addByte src[i]

proc compress(
    w: var BitWriter,
    dst: var (string | seq[byte]),
    src: openArray[byte],
    start: int,
    tokens: Tokens,
) =
  let lit = buildCodes(tokens.symbolCounts, 15)
  let dist = buildCodes(tokens.distances, 15)
  let header = dynamicHeader(lit, dist)
  # The final flag is already written. All three alternatives spend two
  # more bits on the block type. Only stored blocks must then align.
  let stored = ((-w.count - 2) and 7) + 32 + 8 * (tokens.stop - start)
  let fixed = tokens.cost(FixedLit, FixedDist)
  let dynamic = header.cost + tokens.cost(lit, dist)
  if stored <= min(fixed, dynamic):
    w.store(dst, src, start, tokens.stop)
  elif fixed <= dynamic:
    w.put(dst, 1, 2)
    w.writeTokens(dst, tokens, FixedLit, FixedDist)
  else:
    w.put(dst, 2, 2)
    w.writeHeader(dst, header)
    w.writeTokens(dst, tokens, lit, dist)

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
      let tokens = history.tokenize(src, start, level)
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

proc appendRaw(
    dst: var (string | seq[byte]), src: openArray[byte], level: range[0 .. 9]
) =
  if needsWidePositions(src.len):
    encodeBlocks[int, typeof(dst)](dst, src, level)
  else:
    encodeBlocks[int32, typeof(dst)](dst, src, level)

proc appendZlib(
    dst: var (string | seq[byte]), src: openArray[byte], level: range[0 .. 9]
) =
  dst.addByte 0x78
  dst.addByte byte(Flags[level])
  appendRaw(dst, src, level)
  let checksum = adler32(src)
  for shift in countdown(24, 0, 8):
    dst.addByte byte((checksum shr shift) and 255)

proc appendGzip(
    dst: var (string | seq[byte]), src: openArray[byte], level: range[0 .. 9]
) =
  const Header = [0x1f'u8, 0x8b, 8, 0, 0, 0, 0, 0, 0, 255]
  for b in Header:
    dst.addByte b
  appendRaw(dst, src, level)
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
  if src.sharesStorage(dst):
    appendRaw(dst, @src, level)
  else:
    appendRaw(dst, src, level)

proc addDeflate*(
    dst: var (string | seq[byte]), src: openArray[byte], level: range[0 .. 9] = 6
) {.raises: [].} =
  ## Appends a zlib stream for `src` to `dst`, with the same levels as `deflate`.
  ## `src` may be `dst` or a slice of it, as with `addDeflateRaw`.
  if src.sharesStorage(dst):
    appendZlib(dst, @src, level)
  else:
    appendZlib(dst, src, level)

proc addGzip*(
    dst: var (string | seq[byte]), src: openArray[byte], level: range[0 .. 9] = 6
) {.raises: [].} =
  ## Appends one gzip member (RFC 1952) to `dst`, using the levels of `deflate`.
  ## `src` may be `dst` or a slice of it, as with `addDeflateRaw`.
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
  ## rounding up to at least one block.
  result = newSeqOfCap[byte](min(src.len, StoredSize) + 11)
  appendZlib(result, src, level)

proc deflateRaw*(
    src: openArray[byte], level: range[0 .. 9] = 6
): seq[byte] {.raises: [].} =
  ## Encodes `src` as a raw Deflate stream (RFC 1951) ending at a byte boundary.
  ## Uses the same levels as `deflate`.
  result = newSeqOfCap[byte](min(src.len, StoredSize) + 5)
  appendRaw(result, src, level)

proc gzip*(src: openArray[byte], level: range[0 .. 9] = 6): seq[byte] {.raises: [].} =
  ## Encodes `src` as one deterministic gzip member with no filename or timestamp.
  ## Uses the same levels as `deflate`.
  result = newSeqOfCap[byte](min(src.len, StoredSize) + 23)
  appendGzip(result, src, level)
