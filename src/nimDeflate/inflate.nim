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
## sets that are over-subscribed or incomplete (as in zlib, the literal/length
## or distance alphabet may have just one code of one bit), a code length repeat with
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

from ./adler32 import adler32
import ./hufftables
import ./private/inflatekernel

type
  InflateStatus* = enum
    ## The outcome of one stream. Compressing ends in `isOk` only.
    isOk
      ## the stream is complete. A fixed buffer is exactly full, and growing output
      ## can be shorter than the limit.
    isBadHeader ## invalid zlib or gzip header, or a preset dictionary
    isBadBlockType ## a block of type 3
    isBadStored ## a stored block whose length and its complement differ
    isBadTable
      ## a dynamic block with too many codes, no end-of-block code, a code set that is
      ## over-subscribed or incomplete, or a bad repeat
    isBadCode ## a bit pattern or symbol that no code gives
    isBadDistance ## a match reaching before the current stream or member
    isTruncated ## the input ends before the header or final Deflate block is complete
    isNoChecksum ## missing or incomplete zlib or gzip trailer
    isBadChecksum ## wrong checksum or gzip member size
    isTooLong ## the stream exceeds the buffer size or output limit
    isTooShort ## the stream ends before filling the buffer (fixed buffer only)
    isTrailing ## unexpected bytes follow a verified stream

  InflateResult* = object
    ## The status and byte counts for a fixed buffer.
    ## When `ok` is false, treat the buffer as partial or unverified, with two
    ## exceptions: on `isTrailing`, and on `isTooShort` for zlib and gzip, the first
    ## `written` bytes are the whole output, verified by its checksum. Raw Deflate
    ## has no checksum: a damaged stream can give `isTooShort`, or `isOk`, with wrong
    ## bytes. A record that follows the stream starts at `src[used]` on `isTrailing`
    ## and `isTooShort`, and for raw Deflate also on `isOk`. `gunzipInto` reads a
    ## following gzip member into the result and takes zeros up to the end as padding.
    status*: InflateStatus ## outcome of the decode
    written*: int ## bytes written, unverified on `isNoChecksum` or `isBadChecksum`
    used*: int ## bytes of the input consumed (to where the stream ended or failed)

  Inflated* = object
    ## The result of `inflate`, `inflateRaw` or `gunzip`.
    ## When `ok` is false, treat `data` as partial or unverified, unless the status
    ## is `isTrailing`: `data` then holds a verified result. A record that follows
    ## the stream starts at `src[used]` when the status is `isOk` for `inflateRaw`,
    ## or `isTrailing` for `inflate` and `gunzip`. `gunzip` reads a following gzip
    ## member as part of the same result and takes zeros up to the end as padding,
    ## so they leave the status `isOk`.
    status*: InflateStatus ## outcome of the decode
    data*: seq[byte] ## decoded bytes, possibly partial or unverified on failure
    used*: int ## input bytes consumed up to the end of the stream or the failure

const
  LiteralRoom = 128
    ## what is asked for a literal; the limit and the input's bound may allow less
  CarefulRun = 32 ## symbols decoded carefully after the fast loop first made no progress
  CarefulMax = 4096 ## the most, the run doubling each time it makes none again
  SymbolBits = MaxBits + 5 + MaxBits + 13
    ## the most bits the careful loop takes for one symbol: a match's length code and
    ## extra bits, then its distance code and extra bits

func describe*(s: InflateStatus): string {.raises: [].} =
  ## Returns a short English description of `s`, to show a person or write to a
  ## log. The words may change in any release, so to choose what the program does,
  ## compare the status, not this text. For `isBadHeader`, `isBadBlockType` and
  ## `isBadStored` they also say that this may be the wrong decoder for the data.
  const OrFormat =
    ", or this is the wrong decoder for the data (raw Deflate, zlib or gzip)"
  case s
  of isOk:
    "no problem"
  of isBadHeader:
    "the stream header is not valid" & OrFormat
  of isBadBlockType:
    "a block has the reserved type" & OrFormat
  of isBadStored:
    "a stored block's length does not match its check" & OrFormat
  of isBadTable:
    "a Huffman table is not valid"
  of isBadCode:
    "a Huffman code is not valid"
  of isBadDistance:
    "a match reaches before the start of the data"
  of isTruncated:
    "the compressed data ends too soon"
  of isNoChecksum:
    "the checksum trailer is missing or incomplete"
  of isBadChecksum:
    "the checksum or decoded size does not match"
  of isTooLong:
    "the data is longer than it should be"
  of isTooShort:
    "the data is shorter than it should be"
  of isTrailing:
    "there are bytes after the end of the data"

func ok*(r: InflateResult): bool {.inline, raises: [].} =
  ## Returns true when the status is `isOk`: the stream is complete, it filled the
  ## buffer exactly, and its zlib or gzip checksum matched. Raw Deflate has no
  ## checksum, so damaged input can still give true.
  r.status == isOk

func ok*(r: Inflated): bool {.inline, raises: [].} =
  ## Returns true when the status is `isOk`: `data` is the whole output of a
  ## complete stream, and its zlib or gzip checksum matched. Raw Deflate has no
  ## checksum, so damaged input can still give true.
  r.status == isOk

func resized(data: seq[byte], written, size: int): seq[byte] {.inline.} =
  ## A new sequence of `size` bytes that starts with the first `written` of `data`.
  ## `written` must be at most `data.len` and `size`.
  doAssert written <= min(data.len, size), "resized: written is over data.len or size"
  result = newSeqUninit[byte](size)
  # A slice copies byte by byte, so the bytes go over in one block. With nothing
  # written, either sequence may have no first byte to take the address of.
  if written > 0:
    copyMem(addr result[0], addr data[0], written)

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
      dst = dst.resized(written, limit)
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
    if rd.cnt < SymbolBits:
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
  var clh {.noinit.}: Huff
  if not clh.build(cl, false):
    return isBadTable
  var lens: array[286 + 30, uint8]
  let total = hlit + hdist
  var idx = 0
  while idx < total:
    # Any bound from 7 up is right here: a code-length code has at most 7 bits.
    if rd.cnt < MaxBits:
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
      # A run of zeros only moves on: `lens` starts as zeros.
      if v != 0:
        for i in idx ..< idx + rep:
          lens[i] = v.uint8
      idx += rep
  if lens[256] == 0:
    return isBadTable
  if not lit.build(lens.toOpenArray(0, hlit - 1), true) or
      not dist.build(lens.toOpenArray(hlit, total - 1), true):
    return isBadTable
  lit.buildWide(false)
  dist.buildWide(true)
  result = isOk

func storedRun(src: openArray[byte], pos, held, room: int, final: bool): int =
  ## The bytes that a stored block and the stored blocks right after it have in
  ## `src`. The block's own `held` bytes start at `pos`, and `final` says that it
  ## is the stream's last. Only bytes that are there count, never a claimed length,
  ## and no further header is read once the count reaches `room`.
  const HeaderLen = 5 # the block's type in a byte of its own, length, complement
  result = held
  var at = pos + held
  var done = final # nothing more to count: the last block, or not a stored one
  while not done and result < room and src.len - at >= HeaderLen:
    let n = src[at + 1].int or (src[at + 2].int shl 8)
    let nn = src[at + 3].int or (src[at + 4].int shl 8)
    if (src[at] and 6) != 0 or n != (nn xor 0xFFFF):
      done = true # another type of block, or damage: the decoder reports it
    else:
      done = (src[at] and 1) == 1
      at += HeaderLen
      let part = min(n, src.len - at)
      result += part
      at += part

proc inflateStored(
    src: openArray[byte],
    rd: var Reader,
    dst: var auto,
    limit: int,
    o: var int,
    final: bool,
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
        if count > dst.len - o:
          # Data that did not compress is a long run of these blocks. Room for all of
          # it at once saves moving the output each time its length doubles.
          let run = storedRun(src, rd.pos, min(n, available), room, final)
          dst.grow(o, run, limit)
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

proc decodeBlocks*(
    src: openArray[byte], dst: var auto, limit: int, start: static[int] or int
): InflateResult =
  ## Decodes one Deflate stream into `dst` starting at `start`. Matches can only
  ## refer to this stream. `written` includes the prefix, and `limit` bounds the
  ## total. Leave spare room for another stream, even in a fixed buffer.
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
        st = inflateStored(src, rd, dst, limit, o, fin)
      of 1:
        st = inflateCodes(src, rd, dst, limit, o, start, FixedLit, FixedDist)
      of 2:
        # `build` sets every entry that is read; clearing them first is wasted work
        var lit {.noinit.}, dist {.noinit.}: Huff
        st = readDynamic(src, rd, lit, dist)
        if st == isOk:
          st = inflateCodes(src, rd, dst, limit, o, start, lit, dist)
      else:
        st = isBadBlockType
  result = InflateResult(status: st, written: o, used: rd.pos - (rd.cnt shr 3))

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
  ## `src` and `dst` must not overlap.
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
  ## `src` and `dst` must not overlap.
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
    data = data.resized(written, written)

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
