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

import std/[assertions, random, sequtils]

import nimDeflate/[inflate, pieceblocks]
import utils/deflatewrite

type Cuts = object
  firstIn, firstOut, inChunk, outChunk: int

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
  var
    inPos, outPos = 0
    inEnd = min(raw.len, cuts.firstIn)
    room = cuts.firstOut
    final = inEnd == raw.len and not late
  for _ in 0 .. raw.len + want.data.len + 3:
    dst[room] = 0xA5
    let r = s.resumeBlocks(
      raw.toOpenArray(inPos, inEnd - 1), dst.toOpenArray(0, room - 1), final
    )
    doAssert r.consumed in 0 .. inEnd - inPos, name & ": input count exceeds buffer"
    doAssert r.written in 0 .. room, name & ": output count exceeds buffer"
    doAssert dst[room] == 0xA5, name & ": wrote beyond room"
    inPos += r.consumed
    doAssert r.used in 0'i64 .. inPos.int64, name & ": used exceeds accepted input"
    doAssert outPos + r.written <= want.data.len, name & ": excess output"
    if r.written > 0:
      doAssert equalMem(addr dst[0], addr want.data[outPos], r.written),
        name & ": output bytes differ"
    outPos += r.written
    doAssert r.total == outPos.int64, name & ": total differs"
    case r.stop
    of fsDone:
      doAssert r.status == want.status,
        name & ": got " & $r.status & ", expected " & $want.status
      doAssert outPos == want.data.len, name & ": output length differs"
      doAssert r.used == want.used.int64, name & ": terminal used differs"
      if r.status == isOk:
        doAssert inPos == want.used, name & ": consumed raw suffix"
      let again = s.resumeBlocks([0xFF'u8], dst, true)
      doAssert again ==
        BlockResult(stop: fsDone, status: r.status, used: r.used, total: r.total),
        name & ": advanced after completion"
      return
    of fsNeedInput:
      doAssert not final, name & ": asked for input after final"
      doAssert inPos == inEnd, name & ": asked for input with bytes left"
      inEnd = min(inEnd + cuts.inChunk, raw.len)
      final = inEnd == raw.len and (not late or (inPos == inEnd))
    of fsNeedOutput:
      doAssert r.written == room, name & ": asked for output with room left"
    room = cuts.outChunk
  doAssert false, name & ": calls did not advance"

proc everyPair(raw: openArray[byte], size: int, name: string) =
  var dst = newSeq[byte](size + 2)
  for limit in -1 .. size + 1:
    let want = inflateRaw(raw, limit)
    for i in 0 .. raw.len:
      for o in 0 .. size + 1:
        for late in [false, true]:
          check(
            raw,
            limit,
            want,
            Cuts(firstIn: i, firstOut: o, inChunk: max(1, raw.len), outChunk: size + 1),
            name,
            dst,
            late,
          )

proc everyCut(raw: openArray[byte], size: int, name: string) =
  let room = size + 1
  var dst = newSeq[byte](room + 1)
  let want = inflateRaw(raw, room)
  doAssert want.status == isOk and want.data.len == size, name & ": invalid fixture"
  for i in 0 .. raw.len:
    check(
      raw,
      room,
      want,
      Cuts(firstIn: i, firstOut: room, inChunk: raw.len, outChunk: room),
      name,
      dst,
    )
    if i < raw.len:
      let short = raw.toOpenArray(0, i - 1).inflateRaw(room)
      check(
        raw.toOpenArray(0, i - 1),
        room,
        short,
        Cuts(firstIn: 1, firstOut: room, inChunk: raw.len, outChunk: room),
        name,
        dst,
        late = true,
      )
  for o in 0 .. room:
    check(
      raw,
      room,
      want,
      Cuts(firstIn: raw.len, firstOut: o, inChunk: raw.len, outChunk: room),
      name,
      dst,
    )
  for limit in 0 .. room:
    check(
      raw,
      limit,
      inflateRaw(raw, limit),
      Cuts(firstIn: raw.len, firstOut: room, inChunk: raw.len, outChunk: room),
      name,
      dst,
    )
  for late in [false, true]:
    check(
      raw,
      room,
      want,
      Cuts(firstIn: 1, firstOut: 1, inChunk: 1, outChunk: 1),
      name,
      dst,
      late,
    )
  var rng = initRand(1951)
  for _ in 0 ..< 12:
    let inChunk = rng.rand(1 .. 93)
    let outChunk = rng.rand(1 .. min(67, room))
    let cuts = Cuts(
      firstIn: rng.rand(0 .. inChunk),
      firstOut: rng.rand(0 .. outChunk),
      inChunk: inChunk,
      outChunk: outChunk,
    )
    check(raw, room, want, cuts, name, dst, late = rng.rand(1) == 1)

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
  everyPair(w.finish(), 1, "empty blocks at limit")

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

proc main*() =
  ringEnds()
  secondDynamic()
  readerPauses()
  emptyAndReset()
  independentCopy()
  invalidBlocks()
  invalidTables()
  emptyBlocksAtLimit()
  let tiny = @[65'u8, 65, 65, 65, 65]
  for raw in [deflateStored(tiny), deflateFixed(tiny), deflateDynamic(tiny)]:
    everyPair(raw, tiny.len, "paired cuts")
    everyPair(raw & @[0xFE'u8, 0xED], tiny.len, "trailing raw suffix")
  let text = toSeq(0 ..< 380).mapIt((it mod 13 + 65).byte)
  everyCut(deflateStored(text), text.len, "stored cuts")
  everyCut(deflateFixed(text), text.len, "fixed cuts")
  everyCut(deflateDynamic(text), text.len, "dynamic cuts")
  everyCut(longCodes(), 323, "long-code cuts")
  everyCut(farMatch(), 32768 + 3 + 2 * 258 + 4, "distance 32768 and overlap cuts")
  echo "BlockState bytes: ", sizeof(BlockState)

when isMainModule:
  main()
