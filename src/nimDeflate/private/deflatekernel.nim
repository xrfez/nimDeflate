## The match search, the tokens and the block writer of the compressor, used by `deflate`
## and `deflater`.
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
import ../huffman

const
  Window* = 32768 ## the farthest distance of a match
  StoredSize* = 65535 ## the most bytes one stored block holds
  BlockExtra* = 13
    ## Room that `compress` and `store` need beside the bytes of a block that may be
    ## stored: the 5 bytes of a stored block's header, and 8 for the last store of a
    ## compressed one. The trailer of zlib or gzip fits into those 8.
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
  # At levels 4 to 9, try the next byte only when the match is shorter than this.
  LazyLimit: array[4 .. 9, int] = [4, 8, 16, 32, 128, 258]
  # Quartering the next search after a good match trades some longer matches
  # for speed. Levels 4 and 5 only search again after shorter matches.
  # Levels 8 and 9 keep the full depth for smaller output.
  GoodMatch = 8
  QuickLevel = 7 ## highest level that shortens the second match search
  FastLevel = 3 ## highest level that leaves bytes of a match out of the index
  # Level 1 indexes only the first and the last byte of a match longer than ShortMatch.
  # Most of the bytes between are never looked at again. The first byte finds the whole
  # match when it comes again. The last one finds what followed it, and keeps a run
  # going past the 258 bytes of one match. zlib's level 1 has the same limit and keeps
  # the first byte alone. Text of bench/sizecorpus.py, size and instructions over zlib's:
  #   all bytes               94.1%  1.41
  #   two at either end       95.2%  1.30
  #   the first and the last  97.9%  1.17
  #   the first               98.8%  1.11, and zeros grow to 4.5 times their size
  ShortMatch = 4 ## longest match that level 1 indexes whole
  # A long match a short distance back is a run: the same few bytes over and
  # over. Levels 2 and 3 index its first byte and its last ones.
  # Indexing the rest took most of the time on zeros. zlib leaves out the inside of
  # any match past 5 or 6 bytes at these levels, but that loses the repeats of text
  # and records and makes them larger.
  # LongRun is the length a match must pass to count as a run. A lower one saves
  # time on shorter runs, but a later search can miss a longer match that starts
  # inside one. Of the kinds in bench/sizecorpus.py only the flat drawings lose by
  # it, at level 3: with 64 they are 1.0% larger than with 192, and still 15%
  # smaller than zlib's. With 32 they would be 2.0% larger than with 192. Outside
  # that list, 16-bit gray rows with spans of 200 to 500 bytes are about 4.5% larger
  # than with 192 at level 3, and still 16% or more smaller than zlib's.
  LongRun = 64 ## longest match that levels 2 and 3 always index whole
  RunEnd = 32 ## bytes indexed at the end of a longer run
  # A triple that starts at one of the last two of those bytes reaches past the
  # run. The 30 before them start every triple of a run whose period is at most 30.
  MaxPeriod = RunEnd - 2 ## farthest distance of a match that counts as a run
  # Levels 1 to 3 search less where nothing matches: after 256 literals in a row a search
  # that finds nothing steps over one byte, after 512 over two, and so on up to 16. A
  # match ends that. The bytes stepped over are indexed all the same, so a later repeat of
  # them can be found. Of a repeat of 19 bytes or more at worst the first 16 go out as
  # literals. A shorter one can be missed whole: a search needs three of its bytes ahead,
  # and two searches can be 17 bytes apart. Noise at level 1, instructions over zlib's, and
  # the size over zlib's of noise that repeats 40 bytes of its own after every 600:
  #   no steps                    1.23  100.0%
  #   one more every 512, to 16   0.99  100.1%
  #   one more every 256, to 8    0.92  100.1%
  #   one more every 256, to 16   0.87  100.1%
  #   one more every 128, to 16   0.82  100.2%
  #   one more every 64, to 16    0.80  101.0%
  # Up to 32 it is 0.83 and the same size, but a repeat then loses up to 32 bytes.
  LiteralsPerStep = 256 ## literals in a row for each byte more that is stepped over
  MaxStep = 16 ## most bytes stepped over between two searches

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
  History*[T] = object
    ## The match search's memory of the source so far: where each three bytes last
    ## began. It goes on from block to block. `T` holds a position plus one.
    # Each bucket points to the newest position with that three-byte hash.
    # A ring of back links keeps the chains across blocks. Positions are
    # one-based so zero ends a chain. `indexed` is the next byte to insert.
    # `tokenize` moves it past bytes it leaves out. Their ring slots keep old
    # links, which no search reads: only inserted positions are ever linked.
    heads, previous: seq[T]
    indexed: int
    matched: int # where the last match ended; what came since are literals
    reach: int # farthest distance of a three-byte match, fixed by the level

  Match = object
    # Length 1 asks the caller to emit a literal. For a match, distance
    # counts bytes back from the position being encoded.
    length, distance: int

  Token = object
    symbol, distance: uint16
    lengthExtra, distSymbol: uint8

  Tokens* = object
    ## The tokens of one block and what they add up to, for choosing its form.
    items: seq[Token]
    stop*: int ## first source byte after these tokens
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

# The bytes indexed at the end of a match start after its first byte, so `indexed`
# never moves back.
static:
  doAssert LongRun >= RunEnd and ShortMatch >= 1

# `rebase` leaves at least a window before the next byte. Where it cuts the count of
# literals in a row short, the count still gives the longest step.
static:
  doAssert Window >= LiteralsPerStep * MaxStep

func distanceSymbol(d: int): int {.inline.} =
  # Two symbols per extra bit count, selected by the next most significant bit.
  let extra = fastLog2((d - 1) or 2) - 1
  result = 2 * extra + ((d - 1) shr extra)

func initHistory*[T](size, level: int): History[T] =
  ## An empty history for `size` bytes of source, to be searched at `level`, 1 to 9.
  # Short inputs fit without wrapping. Longer ones retain the full window.
  let capacity = nextPowerOfTwo(min(size, Window))
  result = History[T](
    heads: newSeq[T](Window),
    previous: newSeq[T](capacity),
    reach: if level <= FastLevel: Window else: ThreeByteReach,
  )

proc moveBack[T](table: var openArray[T], shift: T) =
  # `entry -% shift` cannot wrap: entries are never negative, and `shift` is less than
  # this one. The minus that checks for overflow keeps the C compiler from handling
  # several entries at once, and `shift` comes as a `T` for the same reason.
  for entry in table.mitems:
    entry =
      if entry > shift:
        entry -% shift
      else:
        0

proc rebase*[T](h: var History[T], shift: int) =
  ## Follows a source that lost its first `shift` bytes: every position moves back by as
  ## much, and those dropped are forgotten. `shift` is a multiple of `Window`: any other
  ## amount moves a position to another place in the ring.
  h.heads.moveBack(T(shift))
  h.previous.moveBack(T(shift))
  # A search with less than three bytes ahead indexes nothing, so after many short
  # blocks the dropped bytes may not be indexed yet. No match can reach them any more.
  h.indexed = max(0, h.indexed - shift)
  # Without a match for 2 GiB this would leave the range of a 32-bit `int`.
  h.matched = max(0, h.matched - shift)

func bucket(key: uint32): int {.inline.} =
  result = int(((key and 0xff_ffff'u32) * 0x9E3779B1'u32) shr 17)

func seedKey(src: openArray[byte], pos: int): uint32 {.inline.} =
  # A rolling key: it holds the bytes at `pos` and `pos + 1`, and each step on from
  # there adds the byte at `i + 2`. `bucket` drops the bytes before `i`.
  (src[pos].uint32 shl 8) or src[pos +% 1].uint32

proc link[T](
    heads, previous: var openArray[T], pos, hash, mask: int, head: T
) {.inline.} =
  previous[pos and mask] = head
  heads[hash] = T(pos +% 1)

proc indexBefore[T](
    heads, previous: var openArray[T],
    src: openArray[byte],
    first, pos, mask: int,
    key: var uint32,
) {.inline.} =
  # The next search has three bytes ahead, even for triples that straddle the last block.
  for i in first ..< pos:
    key = (key shl 8) or src[i +% 2].uint32
    let hash = bucket(key)
    link(heads, previous, i, hash, mask, heads[hash])

proc matchLength(src: openArray[byte], candidate, pos, limit: int): int {.inline.} =
  # The caller limits the later position to the source end. Since candidate
  # precedes pos, the same check keeps both loads inside src.
  result = 0
  when nimvm:
    discard # Nim 2.2 has no `copyMem` in a `const`: the last loop compares every byte.
  else:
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

proc search[T](
    previous: openArray[T], src: openArray[byte], pos, depth, limit, mask, head: int
): Match {.inline.} =
  result = Match(length: 1)
  var candidate = head -% 1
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
    candidate = previous[candidate and mask].int -% 1

proc longest[T](h: var History[T], src: openArray[byte], pos, depth: int): Match =
  result = Match(length: 1)
  let limit = min(MaxMatch, src.len - pos)
  if limit >= 3:
    # The ring length is a power of two, so `and mask` wraps an index.
    let mask = h.previous.len - 1
    var key = seedKey(src, h.indexed)
    indexBefore(h.heads, h.previous, src, h.indexed, pos, mask, key)
    h.indexed = pos
    let hash = bucket((key shl 8) or src[pos +% 2].uint32)
    result = search(h.previous, src, pos, depth, limit, mask, h.heads[hash].int)
    if result.length == 3 and result.distance > h.reach:
      result = Match(length: 1)

proc addLiteral(tokens: var Tokens, value: byte) {.inline.} =
  tokens.items.add Token(symbol: value)
  inc tokens.symbolCounts[value]

func isFull*(tokens: Tokens): bool {.inline.} =
  ## Whether the block ends here, however much source follows.
  tokens.items.len >= BlockTokens

proc addLiterals(
    tokens: var Tokens, src: openArray[byte], pos: var int, stop: int
) {.noinline.} =
  # The bytes from `pos` up to `stop`, or as many as the block still takes. Inlined, this
  # rare loop takes registers from the search: 2% more instructions on tables of floats.
  while pos < stop and not tokens.isFull:
    tokens.addLiteral(src[pos])
    inc pos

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

func initTokens*(start, size: int): Tokens =
  ## An empty block that begins at `start`, with `size` bytes of source from there on.
  let room = min(BlockTokens + MaxMatch, size)
  result = Tokens(items: newSeqOfCap[Token](room), stop: start)
  result.symbolCounts[256] = 1 # end of block

func keptAtEnd(m: Match, level: int): int {.inline.} =
  # How many bytes at the end of a match levels 1 to 3 index. The first always is.
  if level == 1 and m.length > ShortMatch:
    result = 1
  elif level > 1 and m.length > LongRun and m.distance <= MaxPeriod:
    result = RunEnd
  else:
    result = m.length

proc fastSteps[T](
    heads, previous: var openArray[T],
    indexed, matched: var int,
    tokens: var Tokens,
    src: openArray[byte],
    bound, level: int,
) {.noinline.} =
  # The fields come apart, not as the `History` they are fields of: with
  # `h: var History[T]` text took 3.5% more instructions at level 1 and 2% at level 3.
  let mask = previous.len - 1
  let depth = SearchDepth[level]
  let searchEnd = min(bound, src.len - 2)
  var pos = tokens.stop
  if pos < searchEnd:
    var nextIndex = indexed
    var matchEnd = matched
    var key = seedKey(src, nextIndex)
    while pos < searchEnd and not tokens.isFull:
      indexBefore(heads, previous, src, nextIndex, pos, mask, key)
      key = (key shl 8) or src[pos +% 2].uint32
      let hash = bucket(key)
      let head = heads[hash]
      let best =
        search(previous, src, pos, depth, min(MaxMatch, src.len - pos), mask, head.int)
      # Searching first keeps the back link at the far end of a full window intact.
      link(heads, previous, pos, hash, mask, head)
      nextIndex = pos +% 1
      if best.length == 1:
        tokens.addLiteral(src[pos])
        pos = nextIndex
        let literals = nextIndex -% matchEnd
        if literals >= LiteralsPerStep:
          let step = min(literals div LiteralsPerStep, MaxStep)
          # Up to the end of the source, not to `bound`: a step cut there would move every
          # search behind it, and the matches would depend on how the input came. The
          # next search indexes these bytes, also when the block ends among them.
          tokens.addLiterals(src, pos, min(nextIndex +% step, src.len))
      else:
        tokens.addMatch(best)
        pos += best.length
        matchEnd = pos
        let kept = keptAtEnd(best, level)
        if kept < best.length:
          nextIndex = pos -% kept
          # Behind a match that ends the source there is no second byte for the key,
          # and no search that needs it.
          if pos < searchEnd:
            key = seedKey(src, nextIndex)
    indexed = nextIndex
    matched = matchEnd
  # The last two bytes can start triples once a later block has more input.
  tokens.addLiterals(src, pos, bound)
  tokens.stop = pos

proc addSteps[T](
    h: var History[T], tokens: var Tokens, src: openArray[byte], bound, level: int
) {.noinline.} =
  # With the assertion in the same routine the C compiler keeps less in registers.
  var pos = tokens.stop
  while pos < bound and not tokens.isFull:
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
      tokens.addLiteral(src[pos])
      inc pos
      best = next
    if best.length == 1:
      tokens.addLiteral(src[pos])
    else:
      tokens.addMatch(best)
    pos += best.length
  tokens.stop = pos

proc tokenize*[T](
    h: var History[T], tokens: var Tokens, src: openArray[byte], bound, level: int
) =
  ## Adds tokens for the source from `tokens.stop` on. Ends when the block is full or
  ## the next step would start at `bound` or later. If no match may reach past the end
  ## of `src`, because the source or the block ends there, `bound` is `src.len`.
  ##
  ## A step is one pass of the outer loop: at levels 1 to 3 a match or at most 17
  ## literals, from level 4 on at most 255 literals and one match, whole or not at all.
  ## It reads up to 513 bytes from its start. If more source is to
  ## follow in this block, `bound` is at most `src.len - 513`. The tokens are then
  ## those the whole source gives. `tokens.stop` then stays below `src.len`, so the
  ## caller knows that more source follows.
  assert bound <= src.len
  if level <= FastLevel:
    fastSteps(h.heads, h.previous, h.indexed, h.matched, tokens, src, bound, level)
  else:
    h.addSteps(tokens, src, bound, level)

func cost(tokens: Tokens, lit, dist: openArray[Code]): int =
  ## Bit cost of these tokens under `lit` and `dist`, extra bits included.
  result = tokens.extraBits
  for i, n in tokens.symbolCounts:
    result += n * lit[i].width
  for i, n in tokens.distances:
    result += n * dist[i].width

proc writeTokens[C: char | byte](
    w: var BitWriter,
    room: var openArray[C],
    at: var int,
    items: openArray[Token],
    lit, dist: openArray[Code],
) =
  # Copies stay in registers. The `var` parameters would be stored for every token.
  var bits = w
  var next = at
  for t in items:
    bits.hold(lit[t.symbol])
    if t.distance != 0:
      bits.hold(t.lengthExtra.int, LenExtra[t.symbol.int - 257])
      bits.hold(dist[t.distSymbol])
      bits.hold(t.distance.int - DistBase[t.distSymbol], DistExtra[t.distSymbol])
    # A match takes at most 48 bits: two codes of 15 bits, and 5 + 13 extra bits.
    bits.flush(room, next)
  bits.hold(lit[256])
  bits.flush(room, next)
  w = bits
  at = next

proc store*(
    w: var BitWriter,
    dst: var (string | seq[byte]),
    src: openArray[byte],
    start, stop: int,
) =
  ## Writes `src[start ..< stop]`, at most `StoredSize` bytes, as a stored block. The
  ## caller has written the bit that says whether the block is the last.
  w.put(dst, 0, 2)
  w.align(dst)
  let length = stop - start
  w.put(dst, length, 16)
  w.put(dst, length xor 65535, 16)
  if length > 0:
    let at = dst.len
    dst.extend(at + length)
    when nimvm:
      for i in 0 ..< length:
        dst[at + i] = typeof(dst[0])(src[start + i])
    else:
      # Checked in danger builds too, as `flush` does. `extend` has made the room.
      doAssert start >= 0 and stop <= src.len, "a stored block outside the source"
      copyMem(addr dst[at], addr src[start], length)

proc compress*(
    w: var BitWriter,
    dst: var (string | seq[byte]),
    src: openArray[byte],
    start: int,
    tokens: Tokens,
) =
  ## Writes the block that begins at `start` and has these `tokens` in the cheapest of
  ## the three forms. The caller has written the bit that says whether it is the last.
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
  else:
    # The room for the whole block, taken once. The block has `w.count` bits that wait,
    # 2 for its type, and as many as its cost says: the header, each code and its extra
    # bits, each counted once. When k of these bits are out, the next `flush` stores
    # eight bytes from byte k div 8 on. As k is less than their sum, no store ends past
    # this room. Should a cost ever be wrong, the check in `flush` stops the program.
    var at = dst.len
    dst.extend(at + (w.count + 2 + min(fixed, dynamic)) div 8 + 8)
    if fixed <= dynamic:
      w.hold(1, 2)
      w.writeTokens(dst, at, tokens.items, FixedLit, FixedDist)
    else:
      w.hold(2, 2)
      w.writeHeader(dst, at, header)
      w.writeTokens(dst, at, tokens.items, lit, dist)
    dst.setLen(at)
