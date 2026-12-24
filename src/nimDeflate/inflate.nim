## Decodes zlib (RFC 1950) and raw Deflate (RFC 1951) streams in plain Nim.
##
## For a known size, `inflateInto` and `inflateRawInto` fill a caller-provided
## buffer of exactly that size without allocating. For an unknown size, `inflate`
## and `inflateRaw` grow a sequence as bytes are decoded, up to a caller-supplied
## limit. Both forms stop when output would exceed the bound. Nothing here raises:
## every failure is a status in the result, beside the bytes decoded before it.
##
## Refused as damaged: a bad zlib header or a preset dictionary, a block type
## of 3, a stored block whose length and its complement differ, Huffman code
## sets that are over-subscribed or incomplete (one distance code of one bit
## is the single incomplete set RFC 1951 allows), a code length repeat with
## nothing to repeat or past the table, a symbol that has no meaning (286,
## 287, distance 30, 31), a distance reaching before the first byte written,
## input that ends inside the zlib header or Deflate blocks, a missing or wrong
## Adler-32, and bytes after the Adler-32.
##
## Speed: while 8 input bytes and 258 bytes of output room remain, `fastCodes` decodes
## literals and matches with no bounds checks, a 64-bit bit buffer refilled once per
## step and one table lookup per symbol. Near either end, and for anything unusual
## (a long code, an invalid symbol), the careful loop decodes the symbol, so the
## statuses, the counts and the bytes written are those of the careful loop alone.

import std/endians

from ./adler32 import adler32
import ./hufftables

type
  InflateStatus* = enum
    ## The outcome of decoding one stream.
    isOk
      ## the stream is complete. A fixed buffer is exactly full, and growing output
      ## can be shorter than the limit.
    isBadHeader ## invalid zlib or gzip header, or a preset dictionary
    isBadBlockType ## a block of type 3
    isBadStored ## a stored block whose length and its complement differ
    isBadTable ## a code set that is over-subscribed or incomplete, or a bad repeat
    isBadCode ## a bit pattern or symbol that no code gives
    isBadDistance ## a match reaching before the current stream or member
    isTruncated ## the input ends before the header or final Deflate block is complete
    isNoChecksum ## missing or incomplete zlib or gzip trailer
    isBadChecksum ## wrong checksum or gzip member size
    isTooLong ## the stream exceeds the buffer size or output limit
    isTooShort ## the stream ends before filling the buffer (fixed buffer only)
    isTrailing ## unexpected bytes follow a verified stream

  InflateResult* = object ## The status and byte counts for a fixed buffer.
    status*: InflateStatus ## outcome of the decode
    written*: int ## bytes written, unverified on `isNoChecksum` or `isBadChecksum`
    used*: int ## bytes of the input consumed (to where the stream ended or failed)

  Inflated* = object ## The result of `inflate`, `inflateRaw` or `gunzip`.
    status*: InflateStatus ## outcome of the decode
    data*: seq[byte] ## decoded bytes, possibly partial or unverified on failure
    used*: int ## input bytes consumed up to the end of the stream or the failure

const
  LiteralRoom = 128
    ## what is asked for a literal; the limit and the input's bound may allow less
  CarefulRun = 32 ## symbols decoded carefully after the fast loop first made no progress
  CarefulMax = 4096 ## the most, the run doubling each time it makes none again

type Reader = object
  buf: uint64
  cnt: int
  pos: int

const
  WideDist = [0, 8, 8, 9, 8, 10, 12, 14]
    ## the least multiple of a distance (1 to 7) that is 8 or more
  ClOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

func describe*(s: InflateStatus): string =
  ## Returns a short description of the decode status.
  case s
  of isOk: "no problem"
  of isBadHeader: "the stream header is not valid"
  of isBadBlockType: "a block has the reserved type"
  of isBadStored: "a stored block's length does not match its check"
  of isBadTable: "a Huffman table is not valid"
  of isBadCode: "a Huffman code is not valid"
  of isBadDistance: "a match reaches before the start of the data"
  of isTruncated: "the compressed data ends too soon"
  of isNoChecksum: "the checksum trailer is missing or incomplete"
  of isBadChecksum: "the checksum or decoded size does not match"
  of isTooLong: "the data is longer than it should be"
  of isTooShort: "the data is shorter than it should be"
  of isTrailing: "there are bytes after the end of the data"

func ok*(r: InflateResult): bool {.inline.} =
  ## Returns true when the decoder completed with status `isOk`.
  r.status == isOk

func ok*(r: Inflated): bool {.inline.} =
  ## Returns true when the decoder completed with status `isOk`.
  r.status == isOk

proc refill(rd: var Reader, src: openArray[byte]) {.inline.} =
  ## Tops the bit buffer up to at least 56 bits while input remains. Bits above
  ## `cnt` may hold the next bytes already; they are the bytes a later refill ORs
  ## in again, so they agree.
  if rd.cnt <= 56:
    if rd.pos <= src.len - 8:
      var raw: uint64
      var v: uint64
      copyMem(addr raw, addr src[rd.pos], 8)
      littleEndian64(addr v, addr raw)
      rd.buf = rd.buf or (v shl rd.cnt)
      let adv = (63 - rd.cnt) shr 3
      rd.pos += adv
      rd.cnt += adv * 8
    else:
      while rd.cnt <= 56 and rd.pos < src.len:
        rd.buf = rd.buf or (src[rd.pos].uint64 shl rd.cnt)
        inc rd.pos
        rd.cnt += 8

func drop(rd: var Reader, n: int) {.inline.} =
  rd.buf = rd.buf shr n
  rd.cnt -= n

proc getBits(rd: var Reader, src: openArray[byte], n: int, v: var int): bool =
  ## Reads `n` (0 to 16) bits; false when the input is short.
  rd.refill(src)
  result = rd.cnt >= n
  if result:
    v = int(rd.buf and ((1'u64 shl n) - 1))
    rd.drop n

proc decodeSym(h: Huff, rd: var Reader): int {.inline.} =
  ## The next symbol, -1 when the input is short, -2 when no code matches.
  let e = h.fast[int(rd.buf and h.mask)].int
  if e != 0:
    let l = e and 15
    if l > rd.cnt:
      result = -1
    else:
      rd.drop l
      result = e shr 4
  else:
    var code = 0
    var first = 0
    var index = 0
    var buf = rd.buf
    result = -2
    # a sparse set has no code that more bits could complete: it is invalid at once
    for l in 1 .. (if h.sparse: 0 else: MaxBits):
      if l > rd.cnt:
        result = -1
        break
      code = code or int(buf and 1)
      buf = buf shr 1
      let c = h.count[l].int
      if code - c < first:
        result = h.symbol[index + (code - first)].int
        rd.drop l
        break
      index += c
      first = (first + c) shl 1
      code = code shl 1

proc copy8(p: ptr UncheckedArray[byte], to, `from`: int) {.inline.} =
  ## Eight bytes inside `p`, one load and one store (the two areas must not overlap).
  var tmp: uint64
  copyMem(addr tmp, addr p[`from`], 8)
  copyMem(addr p[to], addr tmp, 8)

proc copy4(p: ptr UncheckedArray[byte], to, `from`: int) {.inline.} =
  var tmp: uint32
  copyMem(addr tmp, addr p[`from`], 4)
  copyMem(addr p[to], addr tmp, 4)

proc copyMatch(dp: ptr UncheckedArray[byte], op, d, n: int) {.inline.} =
  ## Writes `n` bytes at `op` as the match of distance `d` (1 <= d <= op), exactly
  ## `n`, none beyond: a distance under `n` repeats the bytes just written.
  let stop = op + n
  var i = op
  if d >= 8:
    if n >= 8:
      while stop - i >= 8:
        copy8(dp, i, i - d)
        i += 8
      # the last eight bytes again: what the overlap rewrites is the same
      copy8(dp, stop - 8, stop - 8 - d)
      return
    if n >= 4:
      # two overlapping groups of four
      copy4(dp, op, op - d)
      copy4(dp, stop - 4, stop - 4 - d)
      return
  elif n >= 8:
    # the first eight bytes one by one, then in chunks of a distance of 8 or more
    # that is a multiple of `d`: the bytes repeat with period `d`
    while i < op + 8:
      dp[i] = dp[i - d]
      inc i
    let dd = WideDist[d]
    while stop - i >= 8:
      copy8(dp, i, i - dd)
      i += 8
  while i < stop:
    dp[i] = dp[i - d]
    inc i

# A static zero keeps the raw and zlib loops free of a per-match subtraction.
proc fastCodes(
    src: openArray[byte],
    rd: var Reader,
    dst: var openArray[byte],
    o: var int,
    start: static[int] or int,
    lit, dist: Huff,
) {.noinline.} =
  ## Decodes symbols while 8 input bytes and 258 bytes of room remain, so that no step
  ## needs a bounds check: one refill gives at least 56 bits, and a step takes at most
  ## 10 + 5 + 10 + 13 = 38 of them (only codes of `FastBits` bits or fewer are in the
  ## `wide` tables) and writes at most 258 bytes. It handles only a
  ## literal or a valid match whose codes are in the first-level tables. For anything
  ## else (end of block, a long code, an invalid symbol or distance, a distance before
  ## the start) it stops with `rd` and `o` just before that symbol, and the careful loop
  ## in `inflateCodes` decides what it is. It writes exactly the bytes the careful loop
  ## would write, none beyond them.
  if src.len < 8 or dst.len < 258:
    return
  let sp = cast[ptr UncheckedArray[byte]](addr src[0])
  let dp = cast[ptr UncheckedArray[byte]](addr dst[0])
  let srcStop = src.len - 8
  let dstStop = dst.len - 258
  var buf = rd.buf
  var cnt = rd.cnt
  var pos = rd.pos
  var op = o
  let litMask = lit.mask
  let distMask = dist.mask
  while pos <= srcStop and op <= dstStop:
    var raw: uint64
    var v: uint64
    copyMem(addr raw, addr sp[pos], 8)
    littleEndian64(addr v, addr raw)
    buf = buf or (v shl cnt)
    let adv = (63 - cnt) shr 3
    pos += adv
    cnt += adv * 8
    var e = lit.wide[int(buf and litMask)]
    if (e and KindMask) == KindLiteral:
      # up to three literals on one refill: 3 * 10 bits fit in the 56
      dp[op] = (e shr 16).byte
      inc op
      let l = int(e and 15)
      buf = buf shr l
      cnt -= l
      e = lit.wide[int(buf and litMask)]
      if (e and KindMask) == KindLiteral:
        dp[op] = (e shr 16).byte
        inc op
        let l = int(e and 15)
        buf = buf shr l
        cnt -= l
        e = lit.wide[int(buf and litMask)]
        if (e and KindMask) == KindLiteral:
          dp[op] = (e shr 16).byte
          inc op
          let l = int(e and 15)
          buf = buf shr l
          cnt -= l
      continue # a refill before the next symbol: a match needs up to 38 bits
    if (e and KindMask) != KindLength:
      break
    var b = buf shr (e and 15)
    var c = cnt - int(e and 15)
    let le = int((e shr 4) and 15)
    let n = int(e shr 16) + int(b and ((1'u64 shl le) - 1))
    b = b shr le
    c -= le
    let de = dist.wide[int(b and distMask)]
    if de == 0:
      break
    b = b shr (de and 15)
    c -= int(de and 15)
    let dx = int((de shr 4) and 15)
    let d = int(de shr 16) + int(b and ((1'u64 shl dx) - 1))
    if d > op - start:
      break
    buf = b shr dx
    cnt = c - dx
    copyMatch(dp, op, d, n)
    op += n
  # bits of `buf` above `cnt` are the next input bytes, as `refill` expects
  rd.buf = buf
  rd.cnt = cnt
  rd.pos = pos
  o = op

proc grow(dst: var seq[byte], written, need, limit: int) {.inline.} =
  ## Makes room for `need` bytes after the first `written`, or for as many as `limit`
  ## allows. The length doubles, or grows by what is missing when that is more. The
  ## increment is bounded before it is added, so no `limit` can overflow the sum.
  let spare = dst.len - written
  if need > spare:
    let extra = max(dst.len, need - spare)
    let remaining = limit - dst.len
    if remaining > 0 and remaining < dst.len:
      # setLenUninit would double the allocation past the limit on this last growth.
      var full = newSeqUninit[byte](limit)
      full[0 ..< written] = dst.toOpenArray(0, written - 1)
      dst = full
    else:
      dst.setLenUninit(dst.len + min(extra, remaining))

proc inflateCodes(
    src: openArray[byte],
    rd: var Reader,
    dst: var auto,
    limit: int,
    o: var int,
    start: static[int] or int,
    lit, dist: Huff,
): InflateStatus =
  ## The symbols of one Huffman-coded block, to its end-of-block symbol. A `dst`
  ## that is a seq grows up to `limit`; any other is the caller's buffer.
  var careful = 0 # symbols still to be decoded before the fast loop is tried again
  var run = CarefulRun
  while true:
    if careful > 0:
      dec careful
    else:
      let before = o
      fastCodes(src, rd, dst, o, start, lit, dist)
      if o == before:
        # no progress (long codes, or the ends of the data): do not pay for the
        # fast loop on each of the next symbols; wait longer each time it fails again
        careful = run
        run = min(run * 2, CarefulMax)
      else:
        run = CarefulRun
    rd.refill(src)
    var sym = lit.decodeSym(rd)
    if sym < 0:
      return (if sym == -1: isTruncated else: isBadCode)
    if sym < 256:
      when dst is seq[byte]:
        if o == dst.len:
          dst.grow(o, LiteralRoom, limit)
      if o >= dst.len:
        return isTooLong
      dst[o] = sym.byte
      inc o
    elif sym == 256:
      return isOk
    else:
      sym -= 257
      if sym >= LenBase.len:
        return isBadCode
      let le = LenExtra[sym].int
      if rd.cnt < le:
        return isTruncated
      let n = LenBase[sym].int + int(rd.buf and ((1'u64 shl le) - 1))
      rd.drop le
      let ds = dist.decodeSym(rd)
      if ds < 0:
        return (if ds == -1: isTruncated else: isBadCode)
      if ds >= DistBase.len:
        return isBadCode
      let de = DistExtra[ds].int
      if rd.cnt < de:
        return isTruncated
      let d = DistBase[ds].int + int(rd.buf and ((1'u64 shl de) - 1))
      rd.drop de
      if d > o - start:
        return isBadDistance
      when dst is seq[byte]:
        dst.grow(o, n, limit)
      if n > dst.len - o:
        when dst is seq[byte]:
          # the part of the match before the limit; byte by byte, it may overlap itself
          while o < dst.len:
            dst[o] = dst[o - d]
            inc o
        return isTooLong
      if d >= n:
        copyMem(addr dst[o], addr dst[o - d], n)
      else:
        for i in o ..< o + n:
          dst[i] = dst[i - d]
      o += n

proc readDynamic(
    src: openArray[byte], rd: var Reader, lit, dist: var Huff
): InflateStatus =
  ## Reads a dynamic block's code tables.
  var hlit, hdist, hclen: int
  if not (
    rd.getBits(src, 5, hlit) and rd.getBits(src, 5, hdist) and rd.getBits(src, 4, hclen)
  ):
    return isTruncated
  hlit += 257
  hdist += 1
  hclen += 4
  if hlit > 286 or hdist > 30:
    return isBadTable
  var cl: array[19, uint8]
  for i in 0 ..< hclen:
    var v: int
    if not rd.getBits(src, 3, v):
      return isTruncated
    cl[ClOrder[i]] = v.uint8
  var clh: Huff
  if not clh.build(cl, false):
    return isBadTable
  var lens: array[286 + 30, uint8]
  let total = hlit + hdist
  var idx = 0
  while idx < total:
    rd.refill(src)
    let sym = clh.decodeSym(rd)
    if sym < 0:
      return (if sym == -1: isTruncated else: isBadCode)
    if sym < 16:
      lens[idx] = sym.uint8
      inc idx
    else:
      var v = 0
      var rep = 3
      var nbits = 3
      if sym == 16:
        if idx == 0:
          return isBadTable
        v = lens[idx - 1].int
        nbits = 2
      elif sym == 18:
        rep = 11
        nbits = 7
      var more: int
      if not rd.getBits(src, nbits, more):
        return isTruncated
      rep += more
      if rep > total - idx:
        return isBadTable
      for _ in 0 ..< rep:
        lens[idx] = v.uint8
        inc idx
  if lens[256] == 0:
    return isBadTable
  if not lit.build(lens.toOpenArray(0, hlit - 1), true) or
      not dist.build(lens.toOpenArray(hlit, total - 1), true):
    return isBadTable
  lit.buildWide(false)
  dist.buildWide(true)
  result = isOk

proc inflateStored(
    src: openArray[byte], rd: var Reader, dst: var auto, limit: int, o: var int
): InflateStatus =
  ## One stored block: its length, the length's complement, then the bytes as they are.
  rd.drop(rd.cnt and 7)
  rd.refill(src)
  if rd.cnt < 32:
    result = isTruncated
  else:
    let n = int(rd.buf and 0xFFFF)
    let nn = int((rd.buf shr 16) and 0xFFFF)
    rd.drop 32
    if n != (nn xor 0xFFFF):
      result = isBadStored
    else:
      # the buffer holds whole bytes only now: hand them back to the input
      rd.pos -= rd.cnt shr 3
      rd.cnt = 0
      rd.buf = 0
      let room = limit - o
      let available = src.len - rd.pos
      result = isOk
      var count = 0
      when dst is seq[byte]:
        # keep what is there; the status names the end that is met first, the input's
        # or the limit's: the claimed length alone does not make the output too long
        count = min(n, min(available, room))
        if count < n:
          result = if available <= room: isTruncated else: isTooLong
        dst.grow(o, count, limit)
      else:
        # a caller's buffer gets the whole block or nothing of it
        if n > room:
          result = isTooLong
        elif n > available:
          result = isTruncated
        else:
          count = n
      if count > 0:
        copyMem(addr dst[o], addr src[rd.pos], count)
        o += count
        rd.pos += count

template decodeBlocks*(
    src: openArray[byte], dst: var typed, limit, start: int
): InflateResult =
  ## Decodes one Deflate stream into `dst` starting at `start`. Matches can only
  ## refer to this stream. `written` includes the prefix, and `limit` bounds the
  ## total. Leave spare room for another stream, even in a fixed buffer.
  # Stays a template: a proc with `start: static[int] or int` (plain and
  # `{.inline.}`) took 9,238,033 instructions against 9,192,033 on 2000 raw
  # streams of 128 bytes (-d:release), 0.5004% more, past the 0.5% bound.
  # zlib x128 was 11,698,033 vs 11,688,033; 2 MB raw 4,512,931 vs 4,512,908;
  # 2 MB zlib 21,281,522 vs 21,281,517.
  block:
    var rd = Reader()
    var o = start
    var fin = false
    var st = isOk
    while st == isOk and not fin:
      rd.refill(src)
      if rd.cnt < 3:
        st = isTruncated
      else:
        fin = (rd.buf and 1) == 1
        let btype = int((rd.buf shr 1) and 3)
        rd.drop 3
        case btype
        of 0:
          st = inflateStored(src, rd, dst, limit, o)
        of 1:
          st = inflateCodes(src, rd, dst, limit, o, start, FixedLit, FixedDist)
        of 2:
          var lit, dist: Huff
          st = readDynamic(src, rd, lit, dist)
          if st == isOk:
            st = inflateCodes(src, rd, dst, limit, o, start, lit, dist)
        else:
          st = isBadBlockType
    InflateResult(status: st, written: o, used: rd.pos - (rd.cnt shr 3))

proc decodeRaw(src: openArray[byte], dst: var auto, limit: int): InflateResult =
  result = decodeBlocks(src, dst, limit, 0)
  when dst is seq[byte]:
    dst.setLen(result.written)
  else:
    if result.status == isOk and result.written < dst.len:
      result.status = isTooShort

proc decodeZlib(src: openArray[byte], dst: var auto, limit: int): InflateResult =
  ## `decodeRaw` between a zlib header and an Adler-32.
  if src.len < 2:
    return InflateResult(status: isTruncated)
  let cmf = src[0].int
  let flg = src[1].int
  if (cmf and 15) != 8 or (cmf shr 4) > 7 or ((cmf shl 8) or flg) mod 31 != 0 or
      (flg and 0x20) != 0:
    return InflateResult(status: isBadHeader, used: 0)
  result = decodeRaw(src.toOpenArray(2, src.len - 1), dst, limit)
  result.used += 2
  if result.status in {isOk, isTooShort}:
    let at = result.used
    if src.len - at < 4:
      result.status = isNoChecksum
    else:
      let want =
        (src[at].uint32 shl 24) or (src[at + 1].uint32 shl 16) or
        (src[at + 2].uint32 shl 8) or src[at + 3].uint32
      let sum =
        # an empty `dst` may have no storage to take a view of; 1 is the sum of no bytes
        if result.written == 0:
          1'u32
        else:
          adler32(dst.toOpenArray(0, result.written - 1))
      if sum != want:
        result.status = isBadChecksum
      else:
        result.used = at + 4
        if result.status == isOk and result.used < src.len:
          result.status = isTrailing

proc inflateRawInto*(
    src: openArray[byte], dst: var openArray[byte]
): InflateResult {.inline, raises: [].} =
  ## Decodes the raw deflate stream `src` (RFC 1951, no zlib header) into `dst`.
  ## `written` and `used` say how far it got; `isOk` means the final block ended
  ## with `dst` exactly full. Bytes after the final block are not looked at.
  decodeRaw(src, dst, dst.len)

proc inflateInto*(
    src: openArray[byte], dst: var openArray[byte]
): InflateResult {.inline, raises: [].} =
  ## Decodes the zlib stream `src` (RFC 1950) into `dst`, which the caller sizes to
  ## exactly what the stream must give. Never writes past `dst`; `isOk` only when
  ## the stream gives exactly `dst.len` bytes, its Adler-32 matches and nothing
  ## follows it. On `isTooShort` `written` bytes are valid. `isNoChecksum` means
  ## the final block ended with a missing or incomplete checksum, even when the
  ## output is shorter than `dst`. `written` gives the length of the complete,
  ## unverified output, and `used` marks the end of the blocks. `isTrailing`
  ## means `written == dst.len` and the checksum was verified, so a caller that
  ## accepts padding after the stream may use the buffer. A short output with a
  ## valid checksum and following bytes gives `isTooShort`.
  decodeZlib(src, dst, dst.len)

func outputBound*(srcLen, limit: int): int =
  ## Bounds growing output by both the caller's limit and the input size.
  # RFC 1951 allows at most 258 bytes per two bits. Compare before multiplying
  # so even a source longer than int.high div 1032 cannot overflow the product.
  const MaxExpansion = 1032
  result = max(0, limit)
  if srcLen <= result div MaxExpansion:
    result = srcLen * MaxExpansion

proc trimExcess*(data: var seq[byte], written: int) {.inline.} =
  ## Releases excess capacity before returning the decoded bytes.
  # setLen keeps the allocation. Release a large overestimate even on failure.
  if data.capacity - written > written:
    data = data[0 ..< written]

proc inflateGrowing(
    src: openArray[byte], limit, sizeHint: int, raw: static bool
): Inflated =
  let bound = outputBound(src.len, limit)
  var data = newSeqUninit[byte](clamp(sizeHint, 0, bound))
  let decoded =
    when raw:
      decodeRaw(src, data, bound)
    else:
      decodeZlib(src, data, bound)
  data.trimExcess(decoded.written)
  result = Inflated(status: decoded.status, data: data, used: decoded.used)

proc inflateRaw*(
    src: openArray[byte], limit: int, sizeHint = 0
): Inflated {.raises: [].} =
  ## Decodes the raw deflate stream `src` (RFC 1951, no zlib header) to at most
  ## `limit` bytes. Negative limits count as zero. On failure `data` holds the
  ## bytes decoded so far, including the full prefix up to the limit on `isTooLong`.
  ## A positive `sizeHint` reserves up to `min(limit, src.len * 1032)` bytes.
  ## Smaller estimates grow as needed. Zero and negative hints reserve nothing.
  ## The returned sequence keeps at most about twice its length in capacity.
  ## Bytes after the final block are ignored. `used` tells where they start.
  result = inflateGrowing(src, limit, sizeHint, raw = true)

proc inflate*(src: openArray[byte], limit: int, sizeHint = 0): Inflated {.raises: [].} =
  ## Decodes the zlib stream `src` (RFC 1950) to at most `limit` bytes, with the same
  ## `limit` and the same bytes on failure as `inflateRaw`. A missing or incomplete
  ## checksum (`isNoChecksum`) or a wrong checksum (`isBadChecksum`) leaves all of the
  ## output in `data`, unverified. `used` marks the end of the blocks in both cases.
  ## `isTrailing` means bytes follow a complete stream with a valid checksum.
  ## As in `inflateRaw`, a positive `sizeHint` estimates the decoded byte count.
  ## The initial allocation is capped by `limit` and `src.len * 1032`.
  result = inflateGrowing(src, limit, sizeHint, raw = false)
