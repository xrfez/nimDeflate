## Removing the `deflate` export made the test fail to compile. Exposing
## Adler-32 or Huffman helpers failed the public-surface assertions.
## Re-exporting `Huff` failed "decoder Huffman table type must stay internal".
## Removing block cost checks exceeded the stored size.
## Disabling the Huffman width limit or the single-code fallback caused
## index defects. Raising the header width limit produced a bad table.
## Setting Flags[6] to 218 instead of 156 failed the level-byte check.
## A fixed ring wasted space on short inputs. Removing its cap exceeded the
## window. The 2 GiB boundary check covers only `needsWidePositions` and failed
## when that predicate always selected 32-bit positions.
## The old string return type failed to compile when checked as `seq[byte]`.
## Clearing the zlib destination before encoding failed "append must preserve byte prefix".
## Adding a byte to the empty raw stream failed "raw stream differs from zlib payload".
## Sending a byte directly to string.add failed to compile with a type mismatch.
## Removing the symbol tie-break or taking a branch before an equally weighted
## leaf changed the expected Huffman widths.
## Taking from an exhausted queue, skipping the sort comparison or keeping
## zero frequencies also changed the widths. Removing the sort index bound
## or assigning a canonical code to width zero raised an index defect.
## Removing the workspace bound raised an index defect for 287 symbols.
## Sorting only before the first tree build or rounding the halved weights down
## changed the expected widths at the 7-bit limit.
## Forcing gzip to level 6 for all nonzero levels failed "three-byte matches
## at distance 4097 in a later block, level 1, gzip".
## Keeping the 65535-byte cut failed "compressible input fits in one token block".
## Removing the token limit failed "nearby triples after cheap literals at level 4".
## Removing the input end check caused an index defect in the dynamic byte fixture.
## Removing the reach check let a three-byte match at distance 4097 through.
## Applying the reach limit to longer matches discarded a four-byte match.
## Starting levels 1 to 3 at 4096 failed "three-byte match at distance 4097, level 1".
## A reach of 4097 failed "three-byte match at distance 4097, level 4".
## Widening the reach by the last block's literal widths failed "three-byte
## matches at distance 4097 in a later block, level 4, deflateRaw"; narrowing
## it by them rejected nearby three-byte matches after cheap literals.
## Allowing one extra token with `<=` made the first block of 16,384 literals final.
## Setting the final flag one byte before the end failed "16,384 literals
## require a nonfinal first block at level 1, deflateRaw".
## Taking 8 bytes less room for a block failed "a block is larger than its cost" in
## `flush`, in every build; for a `const` only, it did not compile. Without that check
## "a store of 8 bytes at 9 of 16" failed, and so did "a cost 24 bits short, fixed codes"
## when run alone; with both changes AddressSanitizer reported a heap-buffer-overflow.
## Without `start >= 0` or `stop <= src.len` in `store` "a stored block from -1" or "a
## stored block to 101" failed. Losing the bits that wait at a block's end failed
## "isTooLong at size 197". Room for 5 bytes beside a small input instead of 13 failed
## "0 bytes of noise moved the result".

import std/[assertions, importutils, random, sets]
import nimDeflate
from nimDeflate/deflate {.all.} import needsWidePositions, encodeBlocks
from nimDeflate/huffman import buildCodes, flush
from nimDeflate/private/deflatekernel {.all.} import
  Tokens, bucket, compress, initHistory, longest, store
import utils/[bytefixtures, deflatecheck, longruns]

const HeaderCounts = [
  0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 2, 1, 1, 1, 9, 1, 1, 9, 1, 9, 1, 1, 5, 9, 1,
  9, 17, 1, 1, 0, 1, 17, 1, 1, 9, 9, 1, 9, 9, 1, 9, 1, 1, 1, 9, 0, 1, 9, 1, 9, 9, 1, 9,
  9, 1, 9, 9, 6, 9, 9, 1, 9, 0, 0, 9, 5, 0, 9, 9, 1, 9, 9, 1, 1, 9, 1, 9, 9, 1, 9, 9, 1,
  9, 0, 1, 9, 1, 0, 9, 9, 1, 1, 9, 1, 1, 9, 1, 9, 9, 1, 9, 9, 1, 9, 9, 1, 1, 9, 1, 5, 1,
  1, 9, 9, 1, 9, 9, 1, 1, 1, 1, 9, 9, 1, 1, 9, 1, 0, 9, 1, 9, 9, 1, 5, 9, 1, 9, 9, 1, 0,
  9, 1, 1, 9, 1, 9, 9, 1, 1, 9, 1, 17, 1, 1, 1, 9, 1, 0, 9, 1, 9, 9, 1, 1, 1, 1, 5, 1,
  1, 9, 9, 0, 9, 9, 9, 9, 9, 1, 17, 0, 1, 1, 1, 1, 1, 9, 1, 9, 9, 1, 9, 9, 1, 9, 9, 1,
  9, 9, 1, 1, 1, 1, 0, 1, 0, 9, 9, 1, 9, 0, 9, 9, 1, 0, 5, 5, 1, 9, 9, 1, 9, 9, 1, 9, 9,
  1, 9, 9, 1, 1, 9, 1, 1, 1, 1, 9, 9, 1, 9, 1, 1, 9, 1, 1, 1, 9, 4, 9, 1, 1, 9, 9,
]

proc headerPast7(): seq[byte] =
  # These counts make the code-length alphabet's own tree deeper than 7 bits.
  # Unique triples keep the block literal, so the counts reach that alphabet.
  var bag: seq[byte] = @[]
  for symbol, count in HeaderCounts:
    for n in 0 ..< count:
      bag.add byte(symbol)
  var rng = initRand(11)
  rng.shuffle(bag)
  var separated = false
  var spins = 0
  while not separated and spins < 10000:
    var seen = initHashSet[int]()
    var clash = -1
    for i in 0 .. bag.len - 3:
      let key = (int(bag[i]) shl 16) or (int(bag[i + 1]) shl 8) or int(bag[i + 2])
      if key in seen:
        clash = i
        break
      seen.incl key
    if clash < 0:
      separated = true
    else:
      let j = rng.rand(bag.high)
      let saved = bag[clash]
      bag[clash] = bag[j]
      bag[j] = saved
      inc spins
  doAssert separated, "could not keep every triple unique"
  result = bag

proc skewed(): seq[byte] =
  # Every triple is unique, including those straddling a pair of separators.
  # The 18 Fibonacci counts plus the separators and end code give depth 17.
  result = @[]
  var a = 1
  var b = 2
  var i = 0
  for symbol in 0 ..< 18:
    for j in 0 ..< a:
      result.add byte(symbol)
      result.add byte(18 + i div 105)
      result.add byte(18 + i mod 105)
      inc i
    (a, b) = (b, a + b)

proc checkWidths(freq, widths: openArray[int], message: string, limit = 15) =
  let codes = buildCodes(freq, limit)
  doAssert codes.len == widths.len, message
  for i, width in widths:
    doAssert codes[i].width == width, message

proc checkHuffmanCodes() =
  checkWidths([0, 0, 0], [1, 0, 0], "empty alphabet needs a fallback code")
  checkWidths([0, 8, 0], [0, 1, 0], "single symbol needs a one-bit code")
  checkWidths(
    [2, 1, 1, 1, 1], [2, 3, 3, 2, 2], "equal-weight leaves must follow symbol order"
  )
  checkWidths([2, 0, 2, 1, 1], [2, 0, 2, 2, 2], "leaves must win ties with branches")
  checkWidths(
    [1, 1, 1, 1, 2], [3, 3, 2, 2, 2], "equal-weight branches must follow creation order"
  )
  checkWidths(
    [1, 1, 2, 55, 3, 22, 34, 13, 5, 8],
    [5, 5, 5, 2, 5, 3, 2, 3, 4, 4],
    "halved weights must round up",
    limit = 7,
  )
  checkWidths(
    [513, 66, 18, 1024, 4, 67, 19, 2, 3, 34],
    [2, 4, 5, 1, 7, 4, 5, 7, 6, 5],
    "halved weights must be sorted again",
    limit = 7,
  )

  var wide: array[287, int]
  for count in wide.mitems:
    count = 1
  let codes = buildCodes(wide, 15)
  for i, code in codes:
    doAssert code.width == (if i < 62: 9 else: 8),
      "wrong width past the DEFLATE alphabet"

  var runs: array[33, byte]
  for i in 0 .. runs.high:
    runs[i] = byte(i div 4)
  let raw = @[
    0x0D'u8, 0xC0, 0x05, 0x01, 0x00, 0x30, 0x08, 0x00, 0xB0, 0x0B, 0xD6, 0x3F, 0x31,
    0xDB, 0xE1, 0xF2, 0xF8, 0x04, 0x49, 0xD1, 0xCC, 0x02,
  ]
  let data = @runs
  for level in 1 .. 9:
    let wrapped = check(data, level)
    doAssert wrapped[2 ..< wrapped.len - 4] == raw, "dynamic block bytes changed"
    checkAppends(addDeflate, wrapped, data, level)
    checkRaw(data, wrapped, level)

  let skew = skewed()
  let z = check(skew, 6)
  doAssert (z[2].ord and 6) == 4, "expected dynamic codes"
  doAssert deflate(skew) == z

static:
  doAssert compiles(inflate(deflate([1'u8, 2, 3]), limit = 100))
  doAssert not declared(Huff), "decoder Huffman table type must stay internal"
  doAssert not declared(BitWriter)

proc sizesByCall(data: seq[byte], level: range[0 .. 9]): array[6, (string, int)] =
  ## The compressed size from each call that compresses.
  var raw, zlib, member: seq[byte]
  raw.addDeflateRaw(data, level)
  zlib.addDeflate(data, level)
  member.addGzip(data, level)
  result = [
    ("deflateRaw", deflateRaw(data, level).len),
    ("deflate", deflate(data, level).len),
    ("gzip", gzip(data, level).len),
    ("addDeflateRaw", raw.len),
    ("addDeflate", zlib.len),
    ("addGzip", member.len),
  ]

proc checkReach() =
  block reachByLevel:
    for distance in [4096, 4097]:
      var data = newSeq[byte](distance + 4)
      for i in 0 .. 3:
        data[i] = byte(i + 1)
        data[distance + i] = data[i]
      for level in 1 .. 9:
        let label = " at distance " & $distance & ", level " & $level
        var h = initHistory[int32](data.len, level)
        let short = h.longest(data.toOpenArray(0, distance + 2), distance, 64)
        privateAccess(typeof(short))
        let taken = level <= 3 or distance == 4096
        doAssert short.length == (if taken: 3 else: 1), "three-byte match" & label
        let long = h.longest(data, distance, 64)
        doAssert long.length == 4, "reach must allow a four-byte match" & label

  block reachInLaterBlocks:
    # The noise fills the first block with literals of eight bits, which could
    # pay for a three-byte match at any distance. Behind it every fourth byte
    # is new and the three after it repeat the bytes `distance` back.
    for distance in [4096, 4097]:
      var data = noise(20000)
      let fresh = noise(23000)
      for i in 0 ..< 3000:
        data.add fresh[20000 + i]
        for n in 0 .. 2:
          data.add data[data.len - distance]
      for level in 1 .. 9:
        let taken = level <= 3 or distance == 4096
        for (call, size) in sizesByCall(data, level):
          doAssert (size < 30000) == taken,
            "three-byte matches at distance " & $distance & " in a later block, level " &
              $level & ", " & call & ": " & $size & " bytes"

  block nearbyMatchesAfterCheapLiterals:
    # The hexadecimal digits use short codes. The nearby triples that follow
    # should still be taken as matches at every compression level.
    var digits = noise(60000)
    for b in digits.mitems:
      b = "0123456789abcdef"[b.int and 15].byte
    var data = digits
    let random = noise(4000)
    for i in 0 ..< 3000:
      data.add random[i + 1000]
      for n in 0 .. 2:
        data.add random[3 * random[i].int + n]
    for level in 1 .. 9:
      let triples = deflateRaw(data, level).len - deflateRaw(digits, level).len
      doAssert triples < 10100,
        "nearby triples after cheap literals at level " & $level & ": " & $triples &
          " bytes"

proc checkHistoryStorage() =
  block historyStorage:
    for (size, capacity) in [
      (0, 1),
      (1, 1),
      (128, 128),
      (129, 256),
      (32767, 32768),
      (32768, 32768),
      (32769, 32768),
    ]:
      let h = initHistory[int32](size, 6)
      privateAccess(typeof(h))
      doAssert h.heads.len == 32768, "changed bucket count"
      doAssert h.previous.len == capacity, "wrong ring size for " & $size
    doAssert not needsWidePositions(high(int32))
    when sizeof(int) > 4:
      doAssert needsWidePositions(high(int32).int + 1), "2 GiB needs wide positions"
      let data = pages(70000)
      var packed: seq[byte] = @[]
      encodeBlocks[int, seq[byte]](packed, data, 6)
      doAssert packed == deflateRaw(data, 6), "wide search changed output"

proc checkZlibAndRaw() =
  block publicRoundTrip:
    for n in [0, 1, 65535, 65536, 200000]:
      let data = pages(n)
      for level in 0 .. 9:
        let z = deflate(data, level)
        let decoded = inflate(z, limit = n)
        doAssert decoded.status == isOk,
          $decoded.status & " at size " & $n & ", level " & $level
        doAssert decoded.used == z.len and decoded.data == data
        checkAppends(addDeflate, z, data, level)
        checkRaw(data, z, level)

  block mixedBlocks:
    let data = pages(65535) & noise(65535) & pages(4096)
    for level in 0 .. 9:
      let z = check(data, level)
      checkAppends(addDeflate, z, data, level)
      checkRaw(data, z, level)

proc checkBlocks() =
  block tokenBlocks:
    let repeated = newSeq[byte](200000)
    let stored = deflateRaw(noise(65536), 0)
    doAssert stored[0 .. 2] == @[0'u8, 255, 255], "level zero keeps its byte cut"
    let random = noise(60000)
    for level in 1 .. 9:
      let packed = deflateRaw(repeated, level)
      doAssert (packed[0] and 1) == 1, "compressible input fits in one token block"
      let blocks = deflateRaw(random, level)
      doAssert (blocks[0] and 6) == 0, "noise starts with a stored block"
      let len = blocks[1].int or (blocks[2].int shl 8)
      doAssert len in 16383 ..< 17000, "first stored block has too many input bytes"
      doAssert (blocks[0] and 1) == 0, "first noise block must be nonfinal"

  block exactTokenLimit:
    var data: array[16384, byte]
    # The three positions in each group use disjoint byte ranges. The two
    # nonzero bytes encode the group index, making every triple unique,
    # including those that straddle groups.
    for group in 0 ..< data.len div 3:
      data[3 * group + 1] = byte(1 + group div 128)
      data[3 * group + 2] = byte(128 + group mod 128)
    for level in 1 .. 9:
      let raw = deflateRaw(data, level)
      let zlib = deflate(data, level)
      let member = gzip(data, level)
      for (call, header) in [
        ("deflateRaw", raw[0]), ("deflate", zlib[2]), ("gzip", member[10])
      ]:
        doAssert (header and 1) == 0,
          "16,384 literals require a nonfinal first block at level " & $level & ", " &
            call
      checkAppends(addDeflateRaw, raw, data, level)
      checkAppends(addDeflate, zlib, data, level)
      checkAppends(addGzip, member, data, level)

  block boundaries:
    for n in [
      0, 1, 2, 3, 4, 7, 16, 127, 256, 257, 258, 259, 260, 261, 32767, 32768, 32769,
      65533, 65534, 65535, 65536, 65537, 131071,
    ]:
      let random = noise(n)
      let text = pages(n)
      let run = newSeq[byte](n)
      for level in 0 .. 9:
        let raw = check(random, level)
        let page = check(text, level)
        let zeros = check(run, level)
        if level > 0:
          if n <= 1:
            doAssert (raw[2].ord and 6) == 2, "expected fixed codes"
          if n >= 32767:
            doAssert (raw[2].ord and 6) == 0, "expected stored noise"
            doAssert page.len < n div 4, "page did not compress"
            doAssert zeros.len < n div 100, "run did not compress"

  block firstBlockEnd:
    # Noise makes about one token a byte, so the first block ends at, just
    # before or just after the end of the input.
    for n in 16383 .. 16440:
      let data = noise(n)
      for level in [1, 6]:
        discard check(data, level)

  block headerLimit:
    let data = headerPast7()
    for level in 1 .. 9:
      let z = check(data, level)
      doAssert (z[2].ord and 6) == 4, "expected dynamic codes at level " & $level

proc stopsShort[D: string | seq[byte]](dst: D, data: seq[byte], short: int): bool =
  ## Whether a block of `data` whose cost is `short` bits less than it takes stops the
  ## program.
  var history = initHistory[int32](data.len, 6)
  var tokens = history.tokenBlock(data, 0, 6)
  privateAccess(Tokens)
  tokens.extraBits -= short
  var w = huffman.BitWriter()
  var packed = dst
  result = false
  try:
    w.compress(packed, data, 0, tokens)
  except AssertionDefect:
    result = true

proc checkRoom() =
  ## Writing outside the room that was taken must stop the program in every build.
  block lastStore:
    var bytes: array[24, byte]
    for (start, fits) in [(8, true), (9, false)]:
      var w = huffman.BitWriter()
      var at = start
      var stopped = false
      try:
        w.flush(bytes.toOpenArray(0, 15), at)
      except AssertionDefect:
        stopped = true
      doAssert stopped != fits, "a store of 8 bytes at " & $start & " of 16"

  # A Defect on its way out of `compress` leaves the codes allocated, which
  # LeakSanitizer reports.
  when not defined(nimDeflateSanitize):
    let text = pages(300)
    for (data, form) in [(text[0 ..< 12], "fixed codes"), (text, "codes of its own")]:
      # The last store begins in front of the end mark, whose code has at most 15 bits:
      # with 24 bits less it surely ends past the room.
      for (short, stop) in [(0, false), (24, true), (64, true)]:
        let label = "a cost " & $short & " bits short, " & form
        doAssert stopsShort(newSeq[byte](), data, short) == stop, label
        doAssert stopsShort("text", data, short) == stop, label & ", text"

  let data = noise(100)
  for (start, stop, name) in [(-1, 50, "from -1"), (50, 101, "to 101")]:
    var w = huffman.BitWriter()
    var packed: seq[byte] = @[]
    var stopped = false
    try:
      w.store(packed, data, start, stop)
    except AssertionDefect:
      stopped = true
    doAssert stopped, "a stored block " & name

proc checkCapacity() =
  ## The result of a small input stays where it was first allocated, also when its last
  ## store needs room past the end of the stream.
  # Asked where each result is made: a `for` over a list of results copies it on some Nim versions.
  for n in 0 .. 64:
    let data = noise(n)
    template checkRoom(stream: untyped, extra: int) =
      doAssert stream.capacity == n + extra, $n & " bytes of noise moved the result"

    for level in 0 .. 1:
      checkRoom(deflateRaw(data, level), 13)
      checkRoom(deflate(data, level), 15)
      checkRoom(gzip(data, level), 23)

proc checkGzip() =
  block gzipBytes:
    const Abc = [byte('a'), byte('b'), byte('c')]
    const Header = @[0x1f'u8, 0x8b, 8, 0, 0, 0, 0, 0, 0, 255]
    const EmptyTrailer = @[0'u8, 0, 0, 0, 0, 0, 0, 0]
    doAssert gzip(Abc) ==
      Header & @[0x4b'u8, 0x4c, 0x4a, 6, 0, 0xc2, 0x41, 0x24, 0x35, 3, 0, 0, 0],
      "gzip bytes for abc"
    doAssert gzip([]) == Header & @[3'u8, 0] & EmptyTrailer, "gzip empty bytes"
    doAssert gzip([], 0) == Header & @[1'u8, 0, 0, 255, 255] & EmptyTrailer,
      "gzip empty stored bytes"

  block gzipRoundTrip:
    for n in [0, 3, 200000]:
      let data = pages(n)
      for level in 0 .. 9:
        let label = "gzip size " & $n & ", level " & $level
        let packed = gzip(data, level)
        doAssert gzip(data, level) == packed, label & " changed bytes"
        doAssert packed[10 ..< packed.len - 8] == deflateRaw(data, level),
          label & " raw payload differs from deflateRaw"
        checkAppends(addGzip, packed, data, level)
        let grown = gunzip(packed, limit = n)
        doAssert grown.ok and grown.used == packed.len and grown.data == data, label
        var dst = newSeq[byte](n)
        let fixed = gunzipInto(packed, dst)
        doAssert fixed.ok and fixed.used == packed.len and fixed.written == n and
          dst == data, label & " fixed"

proc main*() =
  checkHuffmanCodes()
  checkReach()
  checkHistoryStorage()
  checkZlibAndRaw()
  checkBlocks()
  checkRoom()
  checkCapacity()
  checkGzip()

when isMainModule:
  main()
