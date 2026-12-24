## A frozen copy of `nimDeflate/inflate` as it was before its fast loop was added, kept as the
## reference for the differential test in `tinflate`: the same status, counts and bytes
## of the output buffer must come from both on every input. Do not change it, and do not
## use it outside tests. It was changed once: it takes no view of an empty `dst`, and
## its results are the same.
##
## Inflate: zlib (RFC 1950) and raw deflate (RFC 1951) in plain Nim, for
## input that cannot be trusted.
##
## The caller says how many bytes the stream must decode to and passes a
## buffer of exactly that size. The decoder never writes past it and never
## allocates: a stream that claims more (a "bomb") is refused the moment its
## output would pass the buffer, one that decodes to less is reported with
## the bytes it did write. Nothing here raises: every failure is a status in
## the result, whatever the input.
##
## Refused as damaged: a bad zlib header or a preset dictionary, a block type
## of 3, a stored block whose length and its complement differ, Huffman code
## sets that are over-subscribed or incomplete (one distance code of one bit
## is the single incomplete set RFC 1951 allows), a code length repeat with
## nothing to repeat or past the table, a symbol that has no meaning (286,
## 287, distance 30, 31), a distance reaching before the first byte written,
## input that ends inside the stream, a missing or incomplete Adler-32
## (`isNoChecksum`), a wrong Adler-32, and bytes after the Adler-32.

import std/endians

type
  InflateStatus* = enum
    isOk ## the stream decoded to exactly the buffer's size
    isBadHeader ## the zlib header is wrong or asks for a dictionary
    isBadBlockType ## a block of type 3
    isBadStored ## a stored block whose length and its complement differ
    isBadTable ## a code set that is over-subscribed or incomplete, or a bad repeat
    isBadCode ## a bit pattern or symbol that no code gives
    isBadDistance ## a match reaching before the start of the output
    isTruncated
      ## the input ends before the zlib header or final Deflate block is complete
    isNoChecksum ## the final block ended with a missing or incomplete checksum
    isBadChecksum ## the checksum differs from the output's
    isTooLong ## the stream decodes to more bytes than the buffer holds
    isTooShort ## the stream ends with fewer bytes than the buffer holds
    isTrailing ## bytes follow the checksum

  InflateResult* = object
    status*: InflateStatus
    written*: int ## bytes written, unverified on `isNoChecksum` or `isBadChecksum`
    used*: int ## bytes of the input consumed (to where the stream ended or failed)

const
  FastBits = 10
  MaxBits = 15

type
  Huff = object
    count: array[MaxBits + 1, uint16]
    symbol: array[288, uint16]
    fast: array[1 shl FastBits, uint16] ## symbol shl 4 or length; 0: not here
    sparse: bool ## no code, or one code of one bit: any other pattern is invalid

  Reader = object
    buf: uint64
    cnt: int
    pos: int

const
  LenBase = [
    3'u16, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83,
    99, 115, 131, 163, 195, 227, 258,
  ]
  LenExtra = [
    0'u8, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5,
    5, 0,
  ]
  DistBase = [
    1'u16, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769,
    1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577,
  ]
  DistExtra = [
    0'u8, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11,
    12, 12, 13, 13,
  ]
  ClOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

func describe*(s: InflateStatus): string =
  ## A short phrase for a refusal, for a caller's message.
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
  r.status == isOk

func adler32*(data: openArray[byte]): uint32 =
  ## The Adler-32 checksum of `data` (RFC 1950).
  var a = 1'u32
  var b = 0'u32
  var i = 0
  while i < data.len:
    let stop = min(data.len, i + 5552) # the most bytes before b can overflow 32 bits
    while i < stop:
      a += data[i].uint32
      b += a
      inc i
    a = a mod 65521
    b = b mod 65521
  result = (b shl 16) or a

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

proc build(h: var Huff, lens: openArray[uint8], single: bool): bool =
  ## Builds the decoding tables for the code lengths `lens`. False when the set
  ## is over-subscribed or incomplete; `single` lets one code of one bit pass
  ## (the distance code of RFC 1951; for the literal/length code, a lone end of block).
  h = Huff()
  for l in lens:
    inc h.count[l]
  if h.count[0].int == lens.len:
    h.sparse = true
    return true # no codes at all: nothing decodes
  var left = 1
  for l in 1 .. MaxBits:
    left = left * 2 - h.count[l].int
    if left < 0:
      return false
  if left > 0 and not (single and lens.len - h.count[0].int == 1 and h.count[1] == 1):
    return false
  h.sparse = left > 0
  var offs: array[MaxBits + 2, int]
  var next: array[MaxBits + 2, int] # the first canonical code of each length
  var code = 0
  for l in 1 .. MaxBits:
    offs[l + 1] = offs[l] + h.count[l].int
    code = (code + h.count[l - 1].int * ord(l > 1)) shl 1
    next[l] = code
  for sym in 0 ..< lens.len:
    let l = lens[sym].int
    if l != 0:
      h.symbol[offs[l]] = sym.uint16
      inc offs[l]
      let c = next[l]
      inc next[l]
      if l <= FastBits:
        var rev = 0
        for i in 0 ..< l:
          rev = rev or (((c shr i) and 1) shl (l - 1 - i))
        let entry = (sym shl 4) or l
        var j = rev
        while j < (1 shl FastBits):
          h.fast[j] = entry.uint16
          j += 1 shl l
  result = true

proc decodeSym(h: Huff, rd: var Reader): int {.inline.} =
  ## The next symbol, -1 when the input is short, -2 when no code matches.
  let e = h.fast[int(rd.buf and ((1 shl FastBits) - 1))].int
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

proc inflateCodes(
    src: openArray[byte],
    rd: var Reader,
    dst: var openArray[byte],
    o: var int,
    lit, dist: Huff,
): InflateStatus =
  ## The symbols of one Huffman-coded block, to its end-of-block symbol.
  while true:
    rd.refill(src)
    var sym = lit.decodeSym(rd)
    if sym < 0:
      return (if sym == -1: isTruncated else: isBadCode)
    if sym < 256:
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
      if d > o:
        return isBadDistance
      if n > dst.len - o:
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
  result = isOk

func fixedSets(): (Huff, Huff) =
  var lens: array[288, uint8]
  for i in 0 ..< 288:
    lens[i] = (if i < 144: 8'u8 elif i < 256: 9 elif i < 280: 7 else: 8)
  doAssert result[0].build(lens, false)
  # 32 codes of 5 bits, complete; symbols 30 and 31 are refused when they come up
  var dl32: array[32, uint8]
  for i in 0 ..< 32:
    dl32[i] = 5
  doAssert result[1].build(dl32, false)

const
  FixedSets = fixedSets() ## built once, at compile time
  FixedLit = FixedSets[0]
  FixedDist = FixedSets[1]

proc inflateRawInto*(src: openArray[byte], dst: var openArray[byte]): InflateResult =
  ## Decodes the raw deflate stream `src` (RFC 1951, no zlib header) into `dst`.
  ## `written` and `used` say how far it got; `isOk` means the final block ended
  ## with `dst` exactly full. Bytes after the final block are not looked at.
  var rd = Reader()
  var o = 0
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
        rd.drop(rd.cnt and 7)
        rd.refill(src)
        if rd.cnt < 32:
          st = isTruncated
        else:
          let n = int(rd.buf and 0xFFFF)
          let nn = int((rd.buf shr 16) and 0xFFFF)
          rd.drop 32
          if n != (nn xor 0xFFFF):
            st = isBadStored
          else:
            # the buffer holds whole bytes only now: hand them back to the input
            rd.pos -= rd.cnt shr 3
            rd.cnt = 0
            rd.buf = 0
            if n > dst.len - o:
              st = isTooLong
            elif n > src.len - rd.pos:
              st = isTruncated
            else:
              if n > 0:
                copyMem(addr dst[o], addr src[rd.pos], n)
              o += n
              rd.pos += n
      of 1:
        st = inflateCodes(src, rd, dst, o, FixedLit, FixedDist)
      of 2:
        var lit, dist: Huff
        st = readDynamic(src, rd, lit, dist)
        if st == isOk:
          st = inflateCodes(src, rd, dst, o, lit, dist)
      else:
        st = isBadBlockType
  if st == isOk and o < dst.len:
    st = isTooShort
  result = InflateResult(status: st, written: o, used: rd.pos - (rd.cnt shr 3))

proc inflateInto*(src: openArray[byte], dst: var openArray[byte]): InflateResult =
  ## Decodes the zlib stream `src` (RFC 1950) into `dst`, which the caller sizes to
  ## exactly what the stream must give. Never writes past `dst`; `isOk` only when
  ## the stream gives exactly `dst.len` bytes, its Adler-32 matches and nothing
  ## follows it. On `isTooShort` `written` bytes are valid. `isNoChecksum` gives
  ## all decoded bytes unverified, even when the buffer is too large. `isTrailing`
  ## means the buffer is full and the checksum was verified. A short output with
  ## a valid checksum and following bytes gives `isTooShort`.
  if src.len < 2:
    return InflateResult(status: isTruncated)
  let cmf = src[0].int
  let flg = src[1].int
  if (cmf and 15) != 8 or (cmf shr 4) > 7 or ((cmf shl 8) or flg) mod 31 != 0 or
      (flg and 0x20) != 0:
    return InflateResult(status: isBadHeader, used: 0)
  result = inflateRawInto(src.toOpenArray(2, src.len - 1), dst)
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
