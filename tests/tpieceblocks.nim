## Raw Deflate pauses, including validation at input and output boundaries.
## Skipping history writes lost bytes across a call. Counting unread bytes
## changed used. Keeping speculative bytes consumed a suffix, and keeping only
## speculative bits left stale state. Keeping member history accepted an
## illegal distance. Reopening a finished stream changed its result.
## Skipping reserved block, alphabet, repeat, length, distance and LEN/NLEN
## checks produced a wrong status or indexed outside a table. Checking counts
## before HCLEN lost a truncation. Reversing stored input precedence masked
## missing bytes. Bypassing the budget or terminal limit let output exceed it.
## Skipping final-input handling left an empty final call unfinished.
## Making `if first < written` in `remember` false lost bytes a write carried
## past the ring's end. Making `if first < fromHistory` in `resumeMatch` false
## lost bytes a read carried past that end. Removing `s.clLengths = default(...)`
## in `readTableCounts` kept the first block's lengths past the second HCLEN.
## A view of an empty destination failed under `nim asan` with
## "applying zero offset to null pointer".
## Forcing the length or distance phase repeated a field and changed the output.
## Reading distance extras outside their phase masked a reserved distance code.
## Ignoring short length extras, a short distance code or short distance
## extras changed the status. Ignoring the distance code range indexed outside
## the table, and skipping the history check accepted a distance into the
## previous member.
## In `copyHistory`, removing `back <= h.len` copied "a match before all of a short
## history" and gave "before the start" and the second gzip member excess output;
## removing `n <= back` copied "a match one byte longer than its gap"; removing the
## ring's end gave "wrong byte 40" to the match that passes it. The room check repeats
## the fast loop's margin: with that margin cut to 3 bytes, "a match without its room"
## was left with the check and copied without it. Keeping `history.len` in
## `resetMember` let the second gzip member read the first. Copying `d == op + 1` from
## this call's output read before it. A `copyHistory` that always refuses, or refuses
## its last legal match, failed `fastHistory` alone, for the careful loop decodes the
## same bytes.

import std/[assertions, random, sequtils]

import nimDeflate/[crc32, gunzip, hufftables, inflate, pieceblocks, pieces]
import nimDeflate/private/inflatekernel
import utils/[deflatewrite, pieceschedules]

proc check(
    raw: openArray[byte],
    limit: int,
    want: Inflated,
    cuts: Cuts,
    name: string,
    dst: var seq[byte],
    late = false,
) =
  var s = initBlocks(limit)
  checkSchedule(s, resumeBlocks, raw, want, cuts, name, dst, late)

func expected(raw: openArray[byte], limit: int): Inflated =
  inflateRaw(raw, limit)

proc fixedHeader(w: var BitWriter) =
  w.put(3, 3)

proc tableHeader(w: var BitWriter, hlit, hdist: int, cl: openArray[int]) =
  w.put(5, 3)
  w.put(hlit - 257, 5)
  w.put(hdist - 1, 5)
  w.put(cl.len - 4, 4)
  for l in cl:
    w.put(l, 3)

proc explicitLengths(lit, dist: openArray[int]): BitWriter =
  const cl = [0, 0, 0, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4]
  result.tableHeader(lit.len, dist.len, cl)
  for l in lit:
    result.putCode(l, 4)
  for l in dist:
    result.putCode(l, 4)

proc longCodes(): seq[byte] =
  var
    lit: array[258, int]
    dist: array[16, int]
  for i in 0 ..< 14:
    lit[i] = i + 1
    dist[i] = i + 1
  lit[256] = 15
  lit[257] = 15
  dist[14] = 15
  dist[15] = 15
  var w = explicitLengths(lit, dist)
  let codes = codesOf(lit)
  for i in 0 ..< 320:
    let symbol = i mod 14
    w.putCode(codes[symbol], lit[symbol])
  w.putCode(codes[257], lit[257])
  w.putCode(codesOf(dist)[15], dist[15])
  w.put(0, 6)
  w.putCode(codes[256], lit[256])
  result = w.finish()

proc farMatch(): seq[byte] =
  let data = toSeq(0 ..< (32768 + 3)).mapIt((it mod 251).byte)
  var w: BitWriter
  w.putStored(data, false)
  w.putFixed(
    [
      Token(value: 258, dist: 32768),
      Token(value: 258, dist: 1),
      Token(value: 1),
      Token(value: 2),
      Token(value: 3),
      Token(value: 4),
    ],
    true,
  )
  result = w.finish()

proc bad(raw: openArray[byte], status: InflateStatus, used, limit: int, name: string) =
  let want = inflateRaw(raw, limit)
  var dst = newSeq[byte](want.data.len + 2)
  doAssert want.status == status and want.used == used,
    name & ": reference got " & $want.status & " at " & $want.used
  for i in 0 .. raw.len:
    for o in 0 .. want.data.len + 1:
      for late in [false, true]:
        check(
          raw,
          limit,
          want,
          Cuts(firstIn: i, firstOut: o, inChunk: 1, outChunk: 1),
          name,
          dst,
          late,
        )

proc invalidTables() =
  bad([0xFD'u8, 0], isTruncated, 2, 0, "missing HCLEN")
  bad([0xFD'u8, 0, 0], isBadTable, 3, 0, "reserved HLIT")
  bad([0x05'u8, 0x1E], isTruncated, 2, 0, "missing HCLEN with reserved HDIST")
  bad([0x05'u8, 0x1E, 0], isBadTable, 3, 0, "reserved HDIST")
  for cl in [[1, 1, 1, 1], [0, 0, 0, 1], [0, 0, 0, 0]]:
    var w: BitWriter
    w.tableHeader(257, 1, cl)
    let empty = cl[3] == 0
    bad(
      w.finish(), (if empty: isBadCode else: isBadTable), 4, 0, "code-length alphabet"
    )
  var w: BitWriter
  w.tableHeader(257, 1, [1, 0, 0, 1])
  w.putCode(1, 1)
  bad(w.finish(), isBadTable, 4, 0, "repeat without previous length")
  w = BitWriter()
  w.tableHeader(257, 1, [0, 0, 1, 1])
  for _ in 0 .. 1:
    w.putCode(1, 1)
    w.put(127, 7)
  bad(w.finish(), isBadTable, 6, 0, "repeat overrun")
  var lit: array[257, int]
  w = explicitLengths(lit, [0])
  bad(w.finish(), isBadTable, 139, 0, "missing end code")
  lit[256] = 2
  w = explicitLengths(lit, [0])
  bad(w.finish(), isBadTable, 139, 0, "incomplete literal alphabet")
  lit[256] = 1
  w = explicitLengths(lit, [2])
  bad(w.finish(), isBadTable, 139, 0, "incomplete distance alphabet")

proc invalidBlocks() =
  bad([7'u8], isBadBlockType, 1, 0, "reserved block type")
  bad([1'u8, 2, 0, 0xFF], isTruncated, 1, 0, "partial LEN/NLEN")
  bad([1'u8, 2, 0, 0xFF, 0xFF], isBadStored, 5, 0, "invalid LEN/NLEN")
  bad([1'u8, 2, 0, 0xFD, 0xFF, 42], isTruncated, 6, 1, "stored at cap with no input")
  bad([1'u8, 2, 0, 0xFD, 0xFF, 42, 43], isTooLong, 6, 1, "stored at cap with input")
  var w: BitWriter
  w.fixedHeader()
  w.putCode(0xC6, 8)
  bad(w.finish(), isBadCode, 2, 0, "reserved length code")
  w = BitWriter()
  w.fixedHeader()
  w.putCode(1, 7)
  w.putCode(30, 5)
  bad(w.finish(), isBadCode, 2, 0, "reserved distance code")
  w = BitWriter()
  w.putFixed([Token(value: 65), Token(value: 258, dist: 2)], true)
  bad(w.finish(), isBadDistance, 3, 1, "bad distance at cap")
  w = BitWriter()
  w.putFixed([Token(value: 65), Token(value: 258, dist: 1)], true)
  bad(w.finish(), isTooLong, 3, 4, "match cut by limit")

proc emptySeqs() =
  # An empty seq has no storage. A view of it adds zero to a null pointer.
  block empty_dst:
    var
      s = initBlocks(8)
      dst: seq[byte]
    let r = s.resumeBlocks(newSeq[byte](), dst)
    doAssert r.stop == fsNeedInput and r.written == 0 and r.consumed == 0,
      "empty destination changed an empty call"
    let raw = deflateFixed([65'u8])
    let blocked = s.resumeBlocks(raw, dst)
    doAssert blocked.stop == fsNeedOutput and blocked.written == 0 and
      blocked.consumed > 0, "no room did not pause"
  block empty_src:
    var
      s = initBlocks(8)
      src: seq[byte]
      dst = newSeq[byte](8)
    let r = s.resumeBlocks(src, dst)
    doAssert r.stop == fsNeedInput and r.written == 0 and r.consumed == 0,
      "empty input changed a fresh call"

proc emptyAndReset() =
  var
    s: BlockState
    dst: array[8, byte]
  doAssert s.resumeBlocks([], dst).stop == fsNeedInput, "empty call needs input"
  doAssert s.resumeBlocks([], dst, true).status == isTruncated,
    "empty final must finish"
  s = initBlocks(1)
  let first = s.resumeBlocks(deflateFixed([65'u8]), dst)
  doAssert first.status == isOk and first.stop == fsDone and first.total == 1
  s.resetMember()
  var w: BitWriter
  w.putFixed([Token(value: 3, dist: 1)], true)
  let second = s.resumeBlocks(w.finish(), dst, true)
  doAssert second.status == isBadDistance, "match reached into previous member"
  doAssert second.total == 1 and second.used == first.used + 2,
    "reset lost cumulative counts"
  s.resetMember()
  doAssert s.resumeBlocks(deflateFixed([66'u8]), dst, true).status == isTooLong,
    "reset lost cumulative limit"

proc independentCopy() =
  let raw = deflateFixed([65'u8, 65, 65, 65])
  var
    s = initBlocks(4)
    one: array[1, byte]
    dst: array[4, byte]
  let first = s.resumeBlocks(raw, one)
  doAssert first.stop == fsNeedOutput and one[0] == 65
  var fork = s
  one[0] = 0xAB
  let r = fork.resumeBlocks(raw.toOpenArray(first.consumed, raw.high), dst, true)
  doAssert r.stop == fsDone and r.status == isOk and r.written == 3
  doAssert dst[0 .. 2] == @[65'u8, 65, 65],
    "copy lost history when caller overwrote output"
  dst[0] = 0
  let original = s.resumeBlocks(raw.toOpenArray(first.consumed, raw.high), dst, true)
  doAssert original == r and dst[0] == 65, "advance of copy changed original"

proc readerPauses() =
  var
    dst: array[258, byte]
    s = initBlocks(dst.len)
  let partial = s.resumeBlocks([1'u8, 2, 0], dst)
  doAssert partial.stop == fsNeedInput and partial.consumed == 3 and partial.used == 1,
    "used included unread whole bytes"
  let empty = s.resumeBlocks([], dst)
  doAssert empty.stop == fsNeedInput and empty.consumed == 0 and empty.used == 1,
    "empty call changed unread input"

  let raw = deflateFixed([])
  let padded = raw & @[0xFE'u8, 0xFF, 0xFD, 0xFC, 0xAE, 0xDB, 0xEB, 0xDD]
  var
    exact = initBlocks(dst.len)
    fast = initBlocks(dst.len)
  let slowResult = exact.resumeBlocks(raw, dst)
  let fastResult = fast.resumeBlocks(padded, dst)
  doAssert fastResult == slowResult, "fast lookahead consumed raw suffix"
  doAssert fast == exact, "fast lookahead left speculative bits"

proc emptyBlocksAtLimit() =
  var w: BitWriter
  w.putFixed([Token(value: 65)], false)
  w.putStored([], false)
  w.putDynamic([], true)
  everyPair(w.finish(), 1, "empty blocks at limit", expected, check)

const ClOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

proc putLenBlock(w: var BitWriter, final: bool, cl: openArray[int], hclen: int) =
  w.put(ord(final), 1)
  w.put(2, 2)
  w.put(0, 5)
  w.put(0, 5)
  w.put(hclen - 4, 4)
  for i in 0 ..< hclen:
    w.put(cl[ClOrder[i]], 3)
  var lit = newSeq[int](257)
  for i in 1 .. 256:
    lit[i] = 8
  let clCodes = codesOf(cl)
  for length in lit:
    w.putCode(clCodes[length], cl[length])
  w.putCode(clCodes[0], cl[0])
  let litCodes = codesOf(lit)
  w.putCode(litCodes[65], 8)
  w.putCode(litCodes[256], 8)

proc twoDynamicBlocks(): seq[byte] =
  # Symbols 7 and 9 sit past HCLEN 5. Left in place they over-subscribe the next table.
  var w: BitWriter
  var first: array[19, int]
  first[0] = 2
  first[7] = 2
  first[8] = 2
  first[9] = 2
  w.putLenBlock(false, first, 19)
  var second: array[19, int]
  second[0] = 1
  second[8] = 1
  w.putLenBlock(true, second, 5)
  result = w.finish()

proc ringCrossStream(): seq[byte] =
  # A match whose source crosses a window boundary, farther back than any output piece.
  var w: BitWriter
  const fill = 40000
  var data = newSeq[byte](fill)
  for i in 0 ..< fill:
    data[i] = byte((i * 131 + 17) mod 251)
  w.putStored(data, false)
  var
    tokens: seq[Token]
    pos = fill
  tokens.add Token(value: 40, dist: pos - 32760)
  pos += 40
  const distances = [
    1, 2, 3, 4, 5, 8, 13, 16, 32, 64, 100, 128, 200, 255, 256, 257, 300, 511, 512, 1000,
    1024, 2000, 2048, 3000, 4000, 4095, 4096, 8000, 8192, 16000, 16384, 24576, 32767,
    32768,
  ]
  var n = 0
  while pos < 70000:
    let dist = distances[n mod distances.len]
    let length = 3 + (n * 17) mod 256
    tokens.add Token(value: length, dist: dist)
    pos += length
    inc n
  tokens.add Token(value: 40, dist: pos - 65528)
  w.putFixed(tokens, true)
  result = w.finish()

proc ringEnds() =
  let raw = ringCrossStream()
  let want = inflateRaw(raw, 80000)
  doAssert want.status == isOk and want.data.len > 65536,
    "ring fixture: " & $want.status & " len " & $want.data.len
  var dst = newSeq[byte](want.data.len + 2)
  # Widths do not divide the ring, and each is shorter than the wrapping distance.
  for outChunk in [200, 400, 700, 1000, 1600, 2500, 3200, 4000]:
    check(
      raw,
      want.data.len,
      want,
      Cuts(firstIn: raw.len, firstOut: outChunk, inChunk: raw.len, outChunk: outChunk),
      "ring end " & $outChunk,
      dst,
    )

proc matchFields() =
  let prefix = toSeq(0'u8 .. 31'u8)
  # Nine-bit literals shift the fields relative to the byte cuts, so a cut
  # lands in the length extras, distance code and distance extras.
  for literals in 1 .. 4:
    var w: BitWriter
    w.putStored(prefix, false)
    var tokens = newSeqWith(literals, Token(value: 200))
    tokens.add Token(value: 250, dist: 33)
    w.putFixed(tokens, true)
    everyCut(w.finish(), prefix.len + literals + 250, "match fields", expected, check)

proc secondDynamic() =
  let raw = twoDynamicBlocks()
  let want = inflateRaw(raw, 8)
  doAssert want.status == isOk and want.data == @[65'u8, 65],
    "two dynamic blocks: " & $want.status
  var dst = newSeq[byte](8)
  check(
    raw,
    want.data.len,
    want,
    Cuts(firstIn: raw.len, firstOut: 4, inChunk: raw.len, outChunk: 4),
    "second dynamic block",
    dst,
  )
  check(
    raw,
    want.data.len,
    want,
    Cuts(firstIn: 1, firstOut: 1, inChunk: 1, outChunk: 1),
    "second dynamic block cuts",
    dst,
    late = true,
  )

func ringBytes(n: int): seq[byte] =
  # The period, 251, does not divide the ring, so a wrong index gives a wrong byte.
  result = newSeq[byte](n)
  for i in 0 ..< n:
    result[i] = byte((i * 131 + 17) mod 251)

func historyOf(next, len: int): History =
  result = History(next: next, len: len)
  for i, b in ringBytes(WindowSize):
    result.data[i] = b

proc fastTakes(h: History, op, back, n: int, room = 258): bool =
  ## Whether the fast loop itself copies the match of `n` bytes at offset `op` that
  ## starts `back` bytes before this call's output. With `room` 258 it has to stop
  ## after the match.
  let name = "history match of " & $n & " from " & $back & " at " & $op
  var w: BitWriter
  var tokens = newSeqWith(op, Token(value: 200))
  tokens.add Token(value: n, dist: op + back)
  tokens.add newSeqWith(16, Token(value: 1))
  w.putFixed(tokens, true)
  let raw = w.finish()
  var
    rd: Reader
    header: int
    dst = newSeqWith(op + room, 0xA5'u8)
    o = 0
  doAssert rd.getBits(raw, 3, header)
  fastCodes(raw, rd, dst, o, h, FixedLit, FixedDist)
  result = o != op
  if result:
    doAssert o == op + n, name & ": stopped at " & $o
    for i in 0 ..< n:
      doAssert dst[op + i] == h.data[(h.next - back + i) and WindowMask],
        name & ": wrong byte " & $i
  else:
    doAssert rd.pos * 8 - rd.cnt == 3 + 9 * op, name & ": consumed the symbol it left"
  for i in o ..< dst.len:
    doAssert dst[i] == 0xA5, name & ": wrote past its end"

proc fastHistory() =
  let full = historyOf(100, WindowSize)
  doAssert full.fastTakes(0, 140, 40), "a match that ends at the ring's end"
  doAssert not full.fastTakes(0, 140, 41), "a match one byte past the ring's end"
  doAssert full.fastTakes(0, 100, 40), "a match that starts at the ring's start"
  doAssert full.fastTakes(5, 90, 90), "a match as long as its gap"
  doAssert not full.fastTakes(5, 90, 91), "a match one byte longer than its gap"
  doAssert not full.fastTakes(5, 1, 3), "a match one byte before this call's output"
  doAssert historyOf(0, WindowSize).fastTakes(0, WindowSize, 258), "distance 32768"
  doAssert historyOf(WindowSize - 258, WindowSize).fastTakes(0, WindowSize, 258),
    "distance 32768 up to the ring's end"
  let short = historyOf(500, 500)
  doAssert short.fastTakes(3, 500, 258), "the oldest byte of a short history"
  # 501 is one byte more than the short history holds, and the ring's end refuses it
  # as well: `back <= h.len + 1` would pass this test.
  doAssert not short.fastTakes(3, 501, 258), "one byte before a short history"
  doAssert not short.fastTakes(3, 800, 258), "a match before all of a short history"
  doAssert not historyOf(500, 0).fastTakes(0, 300, 3), "a match into no history"
  doAssert not full.fastTakes(3, 400, 258, room = 257), "a match without its room"

proc wrapped(format: DeflateFormat, raw, data: openArray[byte]): seq[byte] =
  case format
  of dfRaw:
    result = @raw
  of dfZlib:
    result = zlibWrap(@raw, data)
  of dfGzip:
    result = @[0x1F'u8, 0x8B, 8, 0, 0, 0, 0, 0, 0, 255] & @raw
    for value in [crc32(data), data.len.uint32]:
      for i in 0 ..< 4:
        result.add byte((value shr (i * 8)) and 255)

proc checkFeed(
    format: DeflateFormat, src: openArray[byte], limit: int, cuts: Cuts, name: string
) =
  let want =
    case format
    of dfRaw:
      inflateRaw(src, limit)
    of dfZlib:
      inflate(src, limit)
    of dfGzip:
      gunzip(src, limit)
  var dst = newSeq[byte](max(cuts.firstOut, cuts.outChunk) + 1)
  var s = initInflater(format, limit)
  checkSchedule(
    s,
    feed,
    src,
    want,
    cuts,
    $format & " " & name,
    dst,
    needsFinal = format != dfRaw,
    allowsTrailingLookahead = format == dfGzip,
  )

proc afterStored(
    size: int,
    match: Token,
    status: InflateStatus,
    name: string,
    lead = 0,
    limits = 0 .. 0,
) =
  ## Feeds `size` stored bytes, then in a call of its own a block of `lead` literals,
  ## `match` and more literals. Each of `limits` counts from the end of the stored bytes;
  ## 0 .. 0 means room for everything.
  var w: BitWriter
  w.putStored(ringBytes(size), false)
  w.putFixed(
    newSeqWith(lead, Token(value: 2)) & @[match] & newSeqWith(16, Token(value: 1)), true
  )
  let raw = w.finish()
  let full = inflateRaw(raw, size + 300)
  doAssert full.status == status, name & ": fixture gives " & $full.status
  for format in DeflateFormat:
    let src = format.wrapped(raw, full.data)
    let header =
      case format
      of dfRaw: 0
      of dfZlib: 2
      of dfGzip: 10
    for extra in limits:
      let limit = size + (if limits.b == 0: 300 else: extra)
      # The first call fills the ring once, so the rest of `size` moves its end.
      checkFeed(
        format,
        src,
        limit,
        Cuts(
          firstIn: header + 5 + size,
          firstOut: WindowSize,
          inChunk: src.len,
          outChunk: 600,
        ),
        name & " limit " & $limit,
      )

proc historyMatches() =
  const Full = WindowSize + 100 # leaves the ring's end 100 bytes back
  afterStored(Full, Token(value: 40, dist: 140), isOk, "ends at the ring's end")
  afterStored(Full, Token(value: 41, dist: 140), isOk, "passes the ring's end")
  afterStored(Full, Token(value: 258, dist: WindowSize), isOk, "distance 32768")
  afterStored(Full, Token(value: 258, dist: 20), isOk, "longer than its gap")
  afterStored(500, Token(value: 258, dist: 500), isOk, "whole short history")
  # 758 leaves the ring's end behind, so only the history's length refuses it.
  for dist in [501, 758]:
    afterStored(500, Token(value: 258, dist: dist), isBadDistance, "before the start")
  # The distance is one byte more than the history holds, and the ring's end refuses it
  # as well: `back <= h.len + 1` would pass this test.
  afterStored(
    WindowSize - 1,
    Token(value: 258, dist: WindowSize),
    isBadDistance,
    "one byte more than the history holds",
  )
  # The literals bring the fast loop to the match with less than 258 bytes of room.
  afterStored(
    500,
    Token(value: 258, dist: 400),
    isOk,
    "limit in a match",
    lead = 20,
    limits = 1 .. 295,
  )

proc historyOfNewMember() =
  let first = dfGzip.wrapped(deflateStored(ringBytes(1000)), ringBytes(1000))
  for dist in [300, 301, 550]:
    var w: BitWriter
    w.putStored(ringBytes(300), false)
    w.putFixed(@[Token(value: 250, dist: dist)] & newSeqWith(8, Token(value: 1)), true)
    let raw = w.finish()
    let src = first & dfGzip.wrapped(raw, inflateRaw(raw, 1000).data)
    doAssert gunzip(src, 2000).status == (if dist == 300: isOk else: isBadDistance)
    checkFeed(
      dfGzip,
      src,
      2000,
      Cuts(
        firstIn: first.len + 10 + 5 + 300,
        firstOut: 2000,
        inChunk: src.len,
        outChunk: 2000,
      ),
      "second member, distance " & $dist,
    )

proc randomStream(rng: var Rand, size: int): seq[byte] =
  ## Fixed, dynamic and stored blocks whose matches reach back any legal distance.
  var w: BitWriter
  var pos = 0
  while pos < size:
    var tokens: seq[Token]
    for _ in 0 ..< 400:
      if pos == 0 or rng.rand(2) == 0:
        tokens.add Token(value: rng.rand(255))
        inc pos
      else:
        let farthest = min(pos, WindowSize)
        let near = rng.rand(1) == 0
        let dist = rng.rand(1 .. (if near: min(farthest, 600) else: farthest))
        tokens.add Token(value: rng.rand(3 .. 258), dist: dist)
        inc pos, tokens[^1].value
    if rng.rand(1) == 0:
      w.putFixed(tokens, false)
    else:
      w.putDynamic(tokens, false)
    let stored = ringBytes(rng.rand(300))
    w.putStored(stored, false)
    inc pos, stored.len
  w.putStored([], true)
  result = w.finish()

proc randomPieces() =
  var rng = initRand(32768)
  for _ in 0 ..< 3:
    let raw = rng.randomStream(100_000)
    let whole = inflateRaw(raw, 1 shl 20)
    doAssert whole.status == isOk, "random stream: " & $whole.status
    for format in DeflateFormat:
      let src = format.wrapped(raw, whole.data)
      for outMost in [600, 4096, 40_000, 65_536]:
        let cuts = Cuts(
          firstIn: rng.rand(src.len),
          firstOut: rng.rand(outMost),
          inChunk: rng.rand(9 .. 5000),
          outChunk: rng.rand(259 .. outMost),
        )
        checkFeed(format, src, whole.data.len, cuts, "random pieces " & $cuts)

proc main*() =
  fastHistory()
  historyMatches()
  historyOfNewMember()
  randomPieces()
  matchFields()
  ringEnds()
  secondDynamic()
  readerPauses()
  emptySeqs()
  emptyAndReset()
  independentCopy()
  invalidBlocks()
  invalidTables()
  emptyBlocksAtLimit()
  let tiny = @[65'u8, 65, 65, 65, 65]
  for raw in [deflateStored(tiny), deflateFixed(tiny), deflateDynamic(tiny)]:
    everyPair(raw, tiny.len, "paired cuts", expected, check)
    everyPair(raw & @[0xFE'u8, 0xED], tiny.len, "trailing raw suffix", expected, check)
  let text = toSeq(0 ..< 380).mapIt((it mod 13 + 65).byte)
  everyCut(deflateStored(text), text.len, "stored cuts", expected, check)
  everyCut(deflateFixed(text), text.len, "fixed cuts", expected, check)
  everyCut(deflateDynamic(text), text.len, "dynamic cuts", expected, check)
  everyCut(longCodes(), 323, "long-code cuts", expected, check)
  everyCut(
    farMatch(),
    32768 + 3 + 2 * 258 + 4,
    "distance 32768 and overlap cuts",
    expected,
    check,
  )
  echo "BlockState bytes: ", sizeof(BlockState)

when isMainModule:
  main()
