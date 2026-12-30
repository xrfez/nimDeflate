## Removing the `deflate` export made the test fail to compile. Exposing
## Adler-32 or Huffman helpers failed the public-surface assertions.
## Re-exporting `Huff` failed "decoder Huffman table type must stay internal".
## Removing match bounds caused index defects. Dropping either lazy-match
## check missed the longer match, and using one search depth erased the
## level difference. Removing block cost checks exceeded the stored size.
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
## Shortening a match by one when byte eight differed failed the match length check.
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
## Keeping full depth failed "eight-byte match at level 6 skips candidate 33".
## Dropping the length check shortened the lazy search after seven bytes.
## Dropping the level check shortened it at level 8. Changing the depth by
## one candidate in either direction failed the bounds at levels 6 and 7.
## Ending the shorter search at level 6 let level 7 reach candidate 65.
## Indexing whole runs at level 3 failed "33 bytes before the end of 65, period 1,
## level 3". Leaving bytes out at level 4 too, in matches of 64 bytes or at period
## 31 failed the same check, as did a period limit of 29. A LongRun of 192 failed
## "33 bytes before the end of 100, period 1, level 2". Indexing one byte less at
## the end of a run failed "32 bytes before the end of 65, period 1, level 2", and
## one more failed for 33 bytes. Without the period limit "period 31, level 2" failed.
## Not writing the back links failed "chain across runs, level 1". A window one
## byte short failed "motif 32768 back, level 1"; one too long raised an index
## defect. Indexing nothing of a run failed "the run goes on in the next block".
## Doing so for wide positions only failed "wide positions changed: run at a block's
## end"; a wide window one byte short failed the same check for "motif behind a run".
## A LongRun of 16 failed to compile.
## Starting steps up to the end of the source instead of the bound failed "text, level
## 1, 97 bytes at a time". The chain gives other tokens with 259 or 507 bytes of
## look-ahead in place of 514, which the test itself asserts.
## Removing `assert bound <= src.len` from `tokenize` raised an IndexDefect where
## "boundPastTheSource" expects the assertion. A chain of 249 literals failed "the
## step must begin with 250 literals".
## Rolling in the middle byte instead of the newest one failed "eight-byte match
## at level 6 skips candidate 33". Skipping the first pending index entry when
## resuming a block failed "text, level 1, 97 bytes at a time".
## At level 1, indexing every byte of a match again failed "level 1 finds the run start",
## as did leaving out the first; leaving out the last, or a `ShortMatch` of 5, failed
## "level 1 indexes other bytes of a match of 5, period 1". At levels 2 and 3, leaving out
## the first byte of a run failed "the first position of a run is indexed, level 2".
## Not seeding the key again behind a match failed "position 112 is linked in the bucket
## of other bytes"; doing so behind a match that ends the source raised an IndexDefect.
## Of the steps over noise: a `MaxStep` of 17 failed "a repeat behind 9005 literals, level
## 1", one more byte every 255 literals "a repeat behind 255 literals, level 1". Not going
## back to single bytes after a match failed "a repeat 200 literals behind a match, level
## 1". Leaving the bytes stepped over out of the index failed "bytes stepped over are not
## indexed, level 1". Indexing the whole of a step that the block's end cuts failed "bytes
## behind the block's last token are indexed", and not cutting it "the step runs over the
## block's end". Ending a step at `bound` failed "noise, level 1, 97 bytes at a time", as
## did counting the literals anew in each call; without `src.len` as its limit it raised an
## IndexDefect.
## Taking 8 bytes less room for a block failed "a block is larger than its cost" in
## `flush`, in every build; for a `const` only, it did not compile. Without that check
## "a store of 8 bytes at 9 of 16" failed, and so did "a cost 24 bits short, fixed codes"
## when run alone; with both changes AddressSanitizer reported a heap-buffer-overflow.
## Without `start >= 0` or `stop <= src.len` in `store` "a stored block from -1" or "a
## stored block to 101" failed. Losing the bits that wait at a block's end failed
## "isTooLong at size 197". Room for 5 bytes beside a small input instead of 13 failed
## "0 bytes of noise moved the result".
## Comparing eight bytes at a time with `copyMem` in a `const` too did not compile on Nim
## 2.2.0: "cannot 'importc' variable at compile time; c_memcpy".
## A `ShortInput` of 65,538 did not compile: "ShortInput - 2 <= high(uint16).int". Without
## that check 65,539 failed "a position wrapped: 65539 bytes, level 1, a match from 1 back"
## in debug, release and danger builds alike, since a conversion to `uint16` is never
## checked. At 65,538 only the last entry wraps, which no search reads. Storing 16-bit
## positions one too high in a `const` failed "pieces give the whole-buffer stream, dfRaw,
## level 1", and "16-bit positions in a const" where that check does not run.

import std/[algorithm, assertions, importutils, random, sequtils, sets, strutils]
import nimDeflate
from nimDeflate/deflate {.all.} import needsWidePositions, encodeBlocks
from nimDeflate/huffman import buildCodes, flush
from nimDeflate/private/deflatekernel {.all.} import
  BlockTokens, History, LenBase, LongRun, Tokens, bucket, compress, initHistory,
  initTokens, longest, store, tokenize
import utils/[bytefixtures, longruns]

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

proc buriedMatch(): seq[byte] =
  # 140 copies of each triple sit in front of the earlier run. Level 6 stops
  # after 128 candidates, so only level 9 reaches the copy.
  const
    span = 24
    decoys = 140
  for i in 0 ..< span:
    result.add byte(i)
  for t in 0 ..< span - 2:
    for k in 0 ..< decoys:
      result.add byte(t)
      result.add byte(t + 1)
      result.add byte(t + 2)
      result.add 255
  for i in 0 ..< span:
    result.add byte(i)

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

proc check(data: seq[byte], level: int): seq[byte] =
  result = deflate(data, level)
  doAssert result[1].ord == [1, 1, 94, 94, 94, 94, 156, 218, 218, 218][level],
    "level " & $level & " flag byte " & $result[1].ord
  var dst = newSeq[byte](data.len)
  let decoded = inflateInto(result, dst)
  doAssert decoded.status == isOk, $decoded.status & " at size " & $data.len
  doAssert decoded.used == result.len and decoded.written == data.len and dst == data
  doAssert deflate(data, level) == result, "encoding changed on second run"
  let blockBytes = if level == 0: 65535 else: 16383
  let stored = data.len + 6 + 5 * max(1, (data.len + blockBytes - 1) div blockBytes)
  doAssert result.len <= stored, "exceeded stored size"
  if level == 0:
    doAssert result.len == stored and (result[2].ord and 6) == 0,
      "level zero must store"

template checkAppends(append, packed, data, level: untyped) =
  var emptyBytes: seq[byte] = @[]
  append(emptyBytes, data, level)
  doAssert emptyBytes == packed, "append to empty byte sequence"
  let prefix = @[0x00'u8, 0xFF, 0x41]
  var prefixedBytes = prefix
  append(prefixedBytes, data, level)
  doAssert prefixedBytes == prefix & packed, "append must preserve byte prefix"

  var text = newStringOfCap(packed.len)
  for b in packed:
    text.add char(b)
  var emptyText = ""
  append(emptyText, data, level)
  doAssert emptyText == text, "append to empty string"
  var prefixedText = "\x00\xFFA"
  append(prefixedText, data, level)
  doAssert prefixedText == "\x00\xFFA" & text, "append must preserve string prefix"

proc checkRaw(data, wrapped: seq[byte], level: int) =
  let raw: seq[byte] = deflateRaw(data, level)
  doAssert raw == wrapped[2 ..< wrapped.len - 4], "raw stream differs from zlib payload"
  let decoded = inflateRaw(raw, limit = data.len)
  doAssert decoded.status == isOk,
    $decoded.status & " for raw size " & $data.len & ", level " & $level
  doAssert decoded.used == raw.len and decoded.data == data
  checkAppends(addDeflateRaw, raw, data, level)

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

proc lazyChain(length, rank: int): (seq[byte], int) =
  const Target = "abcdefghijklmnopqrstuvwxyz012345"
  # At the final copy, the first search finds only the short prefix. One byte
  # later, its "bcd" and the decoys precede the long match in the hash chain.
  let prefix =
    Target[1 ..^ 1] & "!" & repeat("bcd?", rank - 2) & Target[0 ..< length] & "#"
  var data: seq[byte] = @[]
  for c in prefix & Target:
    data.add byte(c)
  result = (data, prefix.len)

proc checkLazyDepth() =
  for (length, level, rank, waits, message) in [
    (7, 6, 33, true, "seven-byte match keeps full lazy depth"),
    (8, 6, 32, true, "level 6 lazy search reaches candidate 32"),
    (8, 6, 33, false, "eight-byte match at level 6 skips candidate 33"),
    (8, 7, 64, true, "level 7 lazy search reaches candidate 64"),
    (8, 7, 65, false, "level 7 lazy search skips candidate 65"),
    (8, 8, 257, true, "level 8 keeps full lazy depth"),
  ]:
    let (data, start) = lazyChain(length, rank)
    var h = initHistory[int32](data.len, level)
    let tokens = h.tokenBlock(data, start, level)
    privateAccess(typeof(tokens))
    privateAccess(typeof(tokens.items[0]))
    doAssert (tokens.items[0].symbol == uint16('a')) == waits, message

  for (level, rank, size) in [(6, 33, 47), (7, 65, 48)]:
    let (data, _) = lazyChain(8, rank)
    let raw = deflateRaw(data, level)
    doAssert raw.len == size, "shorter lazy search changes raw size at level " & $level
    let wrapped = check(data, level)
    checkRaw(data, wrapped, level)
    checkAppends(addDeflate, wrapped, data, level)
    let member = gzip(data, level)
    doAssert member[10 ..< member.len - 8] == raw,
      "gzip payload differs from deflateRaw"
    checkAppends(addGzip, member, data, level)

proc checkMatches() =
  block eighthByteMismatch:
    var data: seq[byte] = @[]
    for c in "abcdefghabcdefgX":
      data.add c.byte
    var h = initHistory[int32](data.len, 6)
    let found = h.longest(data, 8, 1)
    privateAccess(typeof(found))
    doAssert found.length == 7, "a difference in byte eight leaves seven matching bytes"

  block lazy:
    # The last "abc" can match three bytes immediately, or wait one byte
    # and match all of "bcdefghijklmnop".
    var data: seq[byte] = @[]
    for c in "abc!bcdefghijklmnop?abcdefghijklmnop":
      data.add c.byte
    doAssert check(data, 6).len < check(data, 1).len, "missed lazy match"

  block searchDepth:
    let data = buriedMatch()
    let shallow = check(data, 1)
    let deep = check(data, 9)
    doAssert shallow.len - deep.len >= 8,
      "level 9 (" & $deep.len & ") was not smaller than level 1 (" & $shallow.len & ")"

  block history:
    let prefix = noise(65535)
    let suffix = prefix[^32768 .. ^1]
    let repeated = prefix & suffix
    doAssert check(repeated, 6).len < 67000, "lost full-window match"
    let expired = prefix & @[0'u8] & suffix
    discard check(expired, 6)

proc lastMatch(data: seq[byte], level: int): (int, int) =
  ## Length and distance of the match that ends `data`, (1, 0) for a literal.
  result = (1, 0)
  var h = initHistory[int32](data.len, level)
  var start = 0
  while start < data.len:
    let tokens = h.tokenBlock(data, start, level)
    privateAccess(typeof(tokens))
    let last = tokens.items[^1]
    privateAccess(typeof(last))
    result =
      if last.distance == 0:
        (1, 0)
      else:
        (LenBase[last.symbol.int - 257] + last.lengthExtra.int, last.distance.int)
    start = tokens.stop

proc linked(h: History[int32], data: seq[byte]): seq[int] =
  ## The indexed positions in order, each found in the bucket of its own three bytes.
  ## `data` is shorter than the ring, so no slot holds an old link.
  privateAccess(typeof(h))
  for hash, head in h.heads:
    var pos = head.int - 1
    while pos >= 0:
      let key =
        (data[pos].uint32 shl 16) or (data[pos + 1].uint32 shl 8) or data[pos + 2].uint32
      doAssert bucket(key) == hash,
        "position " & $pos & " is linked in the bucket of other bytes"
      result.add pos
      pos = h.previous[pos and (h.previous.len - 1)].int - 1
  result.sort()

proc checkLongMatches() =
  block firstAndLastPositionsOfARun:
    # A pattern of `period` bytes goes on for `length` more, one match. Then come
    # the last bytes of that run again, with the byte that followed it. All of
    # them match only where the run was indexed that far back.
    for (length, period, whole) in [
      (LongRun, 1, true),
      (LongRun + 1, 1, false),
      (100, 1, false),
      (258, 1, false),
      (LongRun + 1, 30, false),
      (LongRun + 1, 31, true),
    ]:
      var run = noise(period)
      for i in 0 ..< length:
        run.add run[i]
      run.add 1'u8
      for back in [32, 33]:
        let data = run & run[^(back + 1) .. ^1]
        for level in 2 .. 9:
          var h = initHistory[int32](data.len, level)
          discard h.tokenBlock(data.toOpenArray(0, run.high), 0, level)
          if level <= 3 and not whole:
            privateAccess(typeof(h))
            doAssert int32(period + 1) in h.heads,
              "the first position of a run is indexed, level " & $level
          let found = h.longest(data, run.len, 1000)
          privateAccess(typeof(found))
          let leftOut = level <= 3 and not whole and back > 32
          doAssert (found.length == back + 1) == not leftOut,
            $back & " bytes before the end of " & $length & ", period " & $period &
              ", level " & $level & ": " & $found.length

  block runStartChangesTheDistance:
    let pattern = "abcdefghijklmnopqrst"
    let text = pattern.repeat(6) & "!" & pattern.repeat(3)
    let data = @(text.toOpenArrayByte(0, text.high))
    for level in 1 .. 3:
      doAssert lastMatch(data, level) == (60, 101),
        "level " & $level & " finds the run start"

  block linksBehindRuns:
    # The key rolls from byte to byte, and starts anew behind the part of a run that is
    # left out. The data is shorter than the ring, so no slot holds an old link.
    let data = noise(7).cycle(15) & noise(40)
    for level in 1 .. 3:
      var h = initHistory[int32](data.len, level)
      discard h.tokenBlock(data, 0, level)
      let links = h.linked(data).len
      doAssert links in 32 .. data.len - 32, "the run is left out in part: " & $links

  block levelOneKeepsBothEndsOfAMatch:
    # Far back or as a run, a match longer than four bytes leaves out all but two.
    for length in [3, 4, 5, 6, 64, 65, 258]:
      for period in [1, 200]:
        let front = noise(period)
        let data = front & front.cycle(258)[0 ..< length] & noise(300 + 40)[300 .. ^1]
        var h = initHistory[int32](data.len, 1)
        let tokens = h.tokenBlock(data, 0, 1)
        privateAccess(Tokens)
        privateAccess(typeof(tokens.items[0]))
        doAssert tokens.items.countIt(it.distance != 0) == 1, "one match is meant"
        var want = toSeq(0 ..< data.len - 2)
        if length > 4:
          want.delete(period + 1 .. period + length - 2)
        # The search indexes what lies before it, so the last triple is still to come.
        doAssert h.linked(data) == want,
          "level 1 indexes other bytes of a match of " & $length & ", period " & $period

  block repeatedRecordsAreIndexed:
    # The record comes back twice, then a piece of its middle: the search must find
    # the second copy, so the inside of a match far back is not left out. Level 1
    # leaves it out and finds the first, which are literals.
    let record = noise(250)
    let data = record & @[1'u8] & record & @[2'u8] & record[100 ..< 120]
    for level in 1 .. 9:
      let distance = if level == 1: 402 else: 151
      doAssert lastMatch(data, level) == (20, distance), "record, level " & $level

  block matchesBehindRuns:
    for level in 1 .. 9:
      for distance in [Window - 1, Window, Window + 1]:
        let data = motifAfterRun(distance)
        let want =
          if distance <= Window:
            (MotifSize, distance)
          else:
            (1, 0)
        doAssert lastMatch(data, level) == want,
          "motif " & $distance & " back, level " & $level
        discard check(data, level)

      let chain = chainAcrossRuns()
      doAssert lastMatch(chain, level) == (MotifSize, 3 * 7000 + MotifSize + 4 + 3),
        "chain across runs, level " & $level
      discard check(chain, level)

proc searchFrom(place: int): int =
  ## Where levels 1 to 3 search first from `place` on, when nothing before it matches:
  ## each 256 literals make the step one byte longer, up to 16.
  result = 0
  while result < place:
    result += 1 + min((result + 1) div 256, 16)

proc checkNoiseSteps() =
  block theSearchStepsOverNoise:
    # A repeat is found where the next search falls into it. From level 4 on that is
    # its first byte.
    for place in [100, 254, 255, 256, 257, 512, 1001, 3999, 4096, 4100, 9005]:
      let front = uniqueTriples(place)
      let data = front & front[50 ..< 90]
      for level in [1, 2, 3, 4, 9]:
        let missed =
          if level <= 3:
            searchFrom(place) - place
          else:
            0
        doAssert missed in 0 .. 16
        doAssert lastMatch(data, level) == (40 - missed, place - 50),
          "a repeat behind " & $place & " literals, level " & $level
        discard check(data, level)

  block aMatchEndsTheSteps:
    let once = uniqueTriples(5200)
    let data =
      once[0 ..< 5000] & once[100 ..< 200] & once[5000 ..< 5200] & once[303 ..< 343]
    for level in 1 .. 3:
      doAssert lastMatch(data, level) == (40, 4997),
        "a repeat 200 literals behind a match, level " & $level

  block bytesSteppedOverAreIndexed:
    let data = uniqueTriples(6000)
    for level in 1 .. 3:
      var h = initHistory[int32](data.len, level)
      discard h.tokenBlock(data, 0, level)
      privateAccess(typeof(h))
      doAssert h.indexed > data.len - 20
      doAssert h.linked(data) == toSeq(0 ..< h.indexed),
        "bytes stepped over are not indexed, level " & $level

  block theBlockEndsInsideAStep:
    # The next block begins with a search, and finds all of a repeat.
    doAssert searchFrom(BlockTokens) > BlockTokens,
      "a step over the block's end is meant"
    let front = uniqueTriples(BlockTokens)
    let data = front & front[50 ..< 90]
    for level in 1 .. 3:
      var h = initHistory[int32](data.len, level)
      let tokens = h.tokenBlock(data, 0, level)
      privateAccess(typeof(h))
      doAssert tokens.stop == BlockTokens, "the step runs over the block's end"
      doAssert h.indexed <= tokens.stop,
        "bytes behind the block's last token are indexed"
      doAssert lastMatch(data, level) == (40, BlockTokens - 50),
        "a repeat at the start of a block, level " & $level

proc checkRunOverBlockEnd() =
  for level in 1 .. 9:
    let (data, stop) = runAtBlockEnd(level)
    var h = initHistory[int32](data.len, level)
    let first = h.tokenBlock(data, 0, level)
    privateAccess(typeof(first))
    let next = h.longest(data, first.stop, 1)
    privateAccess(typeof(next))
    doAssert first.stop == stop, "the run must end the block, level " & $level
    doAssert (next.length, next.distance) == (258, 1),
      "the run goes on in the next block, level " & $level
    doAssert lastMatch(data, level) == (MotifSize, 1001 + MotifSize),
      "motif in the next block, level " & $level
    discard check(data, level)

proc blocksInPieces(data: seq[byte], level, first, growth, ahead: int): seq[Tokens] =
  ## The tokens of each block, when `first` bytes are visible in the first call and
  ## `growth` more in each later one. No step starts with fewer than `ahead` bytes
  ## visible, until all are.
  var h = initHistory[int32](data.len, level)
  var tokens = initTokens(0, data.len)
  var visible = min(first, data.len)
  var ended = false
  while not ended:
    let bound =
      if visible == data.len:
        data.len
      else:
        visible - ahead + 1
    h.tokenize(tokens, data.toOpenArray(0, visible - 1), bound, level)
    ended = tokens.stop == data.len
    privateAccess(Tokens)
    if ended or tokens.items.len >= BlockTokens:
      result.add tokens
      tokens = initTokens(tokens.stop, data.len - tokens.stop)
    else:
      doAssert visible < data.len, "the block neither ended nor filled up"
      visible = min(visible + growth, data.len)

proc checkPieces() =
  block sameTokensInPieces:
    let inputs = [
      ("text", pages(90_000)),
      ("noise", noise(40_000)),
      ("noise with repeats", noiseWithRepeats(40_000)),
      ("mixed", pages(20_000) & noise(20_000) & newSeq[byte](20_000)),
      ("run at a block's end", runAtBlockEnd(level = 1).data),
      ("motif behind a run", motifAfterRun(Window)),
    ]
    for (name, data) in inputs:
      for level in 1 .. 9:
        let whole = blocksInPieces(data, level, data.len, 0, 0)
        for growth in [97, 9973]:
          doAssert blocksInPieces(data, level, 1, growth, 514) == whole,
            name & ", level " & $level & ", " & $growth & " bytes at a time"

  when compileOption("assertions"):
    block boundPastTheSource:
      let data = noise(100)
      var h = initHistory[int32](data.len, 6)
      var tokens = initTokens(0, data.len)
      doAssertRaises AssertionDefect:
        h.tokenize(tokens, data, data.len + 1, 6)

  block chainIsOneStep:
    # The bound lets a single step start, at the first byte of the target.
    let data = chainOfMatches(250)
    let target = data.len - (250 + 258 + 40)
    var h = initHistory[int32](data.len, 9)
    var tokens = initTokens(0, data.len)
    h.tokenize(tokens, data, target, 9)
    doAssert tokens.stop == target, "a step runs into the target"
    privateAccess(Tokens)
    let before = tokens.items.len
    h.tokenize(tokens, data, target + 1, 9)
    privateAccess(typeof(tokens.items[0]))
    let step = tokens.items[before .. ^1]
    doAssert step.len == 251 and step[0 ..< 250].allIt(it.distance == 0),
      "the step must begin with 250 literals: " & $step.len & " tokens"
    doAssert step[250].distance != 0 and tokens.stop == target + 250 + 258,
      "the step must end in a match of 258"

  block chainNeedsTheLookAhead:
    # A longer chain does not fit into the window: its furthest source is 32,634
    # bytes back. Its last search ends 250 + 258 bytes from the start of the step.
    let data = chainOfMatches(250)
    for level in 4 .. 9:
      let whole = blocksInPieces(data, level, data.len, 0, 0)
      doAssert blocksInPieces(data, level, 1, 1, 514) == whole,
        "chain with 514 bytes ahead, level " & $level
    let whole = blocksInPieces(data, 9, data.len, 0, 0)
    doAssert blocksInPieces(data, 9, 1, 1, 508) == whole, "chain with 508 bytes ahead"
    for ahead in [259, 507]:
      doAssert blocksInPieces(data, 9, 1, 1, ahead) != whole,
        "chain with " & $ahead & " bytes ahead gave the same tokens"

proc checkWideRuns() =
  for (name, data) in [
    ("run at a block's end", runAtBlockEnd(level = 1).data),
    ("motif behind a run", motifAfterRun(Window)),
  ]:
    var packed: seq[byte] = @[]
    encodeBlocks[int, seq[byte]](packed, data, 1)
    doAssert packed == deflateRaw(data, 1), "wide positions changed: " & name

proc endsInMatch(front: seq[byte], size, length, distance: int): seq[byte] =
  ## The end of `front` and a repeat of `length` bytes from `distance` back, `size` in all.
  result = front[^(size - length) .. ^1]
  # An earlier repeat, so that levels 1 to 3 search at every byte again. Its length keeps
  # the last block from going out stored, which would hide a match that is missed.
  for i in 0 ..< 2000:
    result[size - 2200 + i] = result[size - 7200 + i]
  result.setLen(size)
  for i in size - length ..< size:
    result[i] = result[i - distance]

proc streamWith[T](data: seq[byte], level: int): seq[byte] =
  ## The raw stream when the tables hold positions as `T`.
  result = @[]
  encodeBlocks[T, seq[byte]](result, data, level)

proc checkPositionWidths() =
  let front = uniqueTriples(65_539)
  for size in 65_535 .. 65_539:
    for level in [1, 3, 6, 9]:
      # The last position that can start a match is three bytes before the end. From
      # level 4 on a match from as far back as 32,768 has at least four bytes.
      let farLength = if level <= 3: 3 else: 4
      for (length, distance) in [(3, 1), (farLength, Window)]:
        let data = front.endsInMatch(size, length, distance)
        let label =
          $size & " bytes, level " & $level & ", a match from " & $distance & " back"
        doAssert lastMatch(data, level) == (length, distance), label
        let expected = streamWith[int32](data, level)
        doAssert deflateRaw(data, level) == expected, "a position wrapped: " & label
        doAssert streamWith[int](data, level) == expected, "64-bit positions: " & label
        # 16 bits are enough for one byte more than the calls give them.
        if size <= 65_537:
          doAssert streamWith[uint16](data, level) == expected,
            "16-bit positions: " & label

proc fastStreams[B: char | byte](
    src: openArray[B]
): array[1 .. 3, array[3, seq[byte]]] =
  for level in 1 .. 3:
    let raw = deflateRaw(src, level)
    let wrapped = deflate(src, level)
    let member = gzip(src, level)
    block:
      checkAppends(addDeflateRaw, raw, src, level)
    block:
      checkAppends(addDeflate, wrapped, src, level)
    block:
      checkAppends(addGzip, member, src, level)
    when (NimMajor, NimMinor) >= (2, 4):
      for (format, packed) in [(dfRaw, raw), (dfZlib, wrapped), (dfGzip, member)]:
        var s = initDeflater(format, level)
        var dst: array[64, byte]
        let first = s.feed(src.toOpenArray(0, 4), dst)
        var streamed = @(dst.toOpenArray(0, first.written - 1))
        let last = s.feed(src.toOpenArray(5, src.high), dst, final = true)
        streamed.add dst.toOpenArray(0, last.written - 1)
        doAssert last.state == fsDone and streamed == packed,
          "pieces give the whole-buffer stream, " & $format & ", level " & $level
    result[level] = [raw, wrapped, member]

const
  FastText = "x12341234123"
  FastStreamsInConst = fastStreams(FastText)
  FastByteStreamsInConst = fastStreams(FastText.toOpenArrayByte(0, FastText.high))

proc steppedStreams(): array[1 .. 3, seq[byte]] =
  # The repeat of eight bytes and more runs in a `const` from Nim 2.4 on, as below.
  let front = uniqueTriples(700)
  for level in 1 .. 3:
    result[level] = deflateRaw(front & front[50 ..< 90], level)

func everyForm[D: string | seq[byte]](text: string): D =
  # A stored block, and one with codes of its own and matches of eight bytes and more.
  result = default(D)
  {.cast(noSideEffect).}:
    result.addDeflateRaw(text, 0)
    result.addDeflateRaw(text, 6)

const
  FormsText =
    "It was the best of times, it was the worst of times, it was the age of " &
    "wisdom, it was the age of foolishness, it was the epoch of belief, it was the " &
    "epoch of incredulity, it was the season of Light, it was the season of Darkness"
  FormsInConst = everyForm[string](FormsText)
  ByteFormsInConst = everyForm[seq[byte]](FormsText)

when (NimMajor, NimMinor) >= (2, 4):
  const SteppedStreamsInConst = steppedStreams()

static:
  doAssert FastByteStreamsInConst == FastStreamsInConst,
    "fast writers with bytes in a const"

proc main*() =
  checkLazyDepth()
  checkHuffmanCodes()
  checkReach()
  checkHistoryStorage()
  checkZlibAndRaw()
  checkBlocks()
  checkRoom()
  checkCapacity()
  checkGzip()
  checkMatches()
  checkLongMatches()
  checkNoiseSteps()
  checkRunOverBlockEnd()
  checkPieces()
  checkWideRuns()
  checkPositionWidths()
  var text = FastText
  doAssert fastStreams(text) == FastStreamsInConst, "fast writers in a const"
  doAssert fastStreams(text.toOpenArrayByte(0, text.high)) == FastStreamsInConst,
    "fast writers with bytes and text"
  for level in 1 .. 3:
    doAssert streamWith[int32](FastText.mapIt(byte(it)), level) ==
      FastStreamsInConst[level][0], "16-bit positions in a const"
  when (NimMajor, NimMinor) >= (2, 4):
    doAssert steppedStreams() == SteppedStreamsInConst, "steps over noise in a const"
  let forms = everyForm[seq[byte]](FormsText)
  doAssert (forms[FormsText.len + 5] and 6) == 4, "the second block has its own codes"
  doAssert ByteFormsInConst == forms, "stored and dynamic blocks in a const"
  doAssert FormsInConst == everyForm[string](FormsText), "the same as text"

when isMainModule:
  main()
