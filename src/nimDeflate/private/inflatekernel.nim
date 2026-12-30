## The Deflate bit reader, symbol decoder and fast loop used by `inflate` and `pieceblocks`.

import std/endians

import ../hufftables

const
  WindowSize* = 32768 ## the farthest distance a match can have
  WindowMask* = WindowSize - 1 ## wraps a ring index into `0 ..< WindowSize`

type
  Reader* = object
    buf*: uint64
    cnt*: int
    pos*: int

  History* = object
    ## The last output of earlier calls within one member, kept in a ring.
    data*: array[WindowSize, byte] ## the ring; `next` and `len` say which bytes it holds
    next*: int ## index in `data` of the next byte to write
    len*: int ## bytes held, the newest just before `next`

const
  WideDist = [0, 8, 8, 9, 8, 10, 12, 14]
    ## the least multiple of a distance (1 to 7) that is 8 or more
  ClOrder* = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

proc refill*(rd: var Reader, src: openArray[byte]) {.inline.} =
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

func drop*(rd: var Reader, n: int) {.inline.} =
  rd.buf = rd.buf shr n
  rd.cnt -= n

proc getBits*(
    rd: var Reader, src: openArray[byte], n: int, v: var int
): bool {.inline.} =
  ## Reads `n` (0 to 16) bits; false when the input is short.
  if rd.cnt < n:
    rd.refill(src)
  result = rd.cnt >= n
  if result:
    v = int(rd.buf and ((1'u64 shl n) - 1))
    rd.drop n

proc decodeSym*(h: Huff, rd: var Reader): int {.inline.} =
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

proc copyHistory(
    h: History, dst: var openArray[byte], op, back, n: int
): bool {.inline.} =
  ## Writes at `op` the `n` bytes that begin `back` bytes before this call's output.
  ## False, with nothing written, when they are not all in the history, when they do
  ## not lie in one unbroken part of the ring, or when `dst` has no room for `n` bytes at `op`.
  # `fastCodes` keeps 258 bytes of room, so the last check never fails there today.
  result = false
  if back <= h.len and n <= back and n <= dst.len - op:
    let at = (h.next - back) and WindowMask
    if n <= WindowSize - at:
      copyMem(addr dst[op], addr h.data[at], n)
      result = true

# A static zero keeps the raw and zlib loops free of a per-match subtraction.
proc fastCodes*(
    src: openArray[byte],
    rd: var Reader,
    dst: var openArray[byte],
    o: var int,
    base: static[int] or int or History,
    lit, dist: Huff,
) {.noinline.} =
  ## Decodes symbols while 8 input bytes and 258 bytes of room remain, so that no step
  ## needs a bounds check: one refill gives at least 56 bits, and a step takes at most
  ## 10 + 5 + 10 + 13 = 38 of them (only codes of `FastBits` bits or fewer are in the
  ## `wide` tables) and writes at most 258 bytes. It handles only a
  ## literal or a valid match whose codes are in the first-level tables. For anything
  ## else (end of block, a long code, an invalid symbol or distance, a distance before
  ## the start) it stops with `rd` and `o` just before that symbol, and the caller's careful
  ## loop (`inflateCodes`, or `decode` in pieceblocks.nim) decides what it is. It writes
  ## exactly the bytes the careful loop would write, none beyond them.
  ##
  ## `base` is the offset in `dst` where the member begins. Decoding in pieces passes its
  ## `History` instead, and `dst` then continues it from offset 0: a match before that
  ## offset is decoded here if `copyHistory` can copy it whole.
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
    when base is History:
      if d <= op:
        copyMatch(dp, op, d, n)
      elif not base.copyHistory(dst, op, d - op, n):
        break
      buf = b shr dx
      cnt = c - dx
    else:
      if d > op - base:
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
