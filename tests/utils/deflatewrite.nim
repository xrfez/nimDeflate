## A small deflate writer for tests: stored, fixed and dynamic blocks and the
## zlib wrapper. It is for making fixtures (and hand-made streams through
## `BitWriter`), not for compressing well.

import std/[algorithm, sequtils]

type
  BitWriter* = object
    bytes*: seq[byte]
    acc: uint64
    n: int

  Token* = object
    ## A literal (`dist` 0, `value` the byte) or a match (`value` the length).
    value*: int
    dist*: int

const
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
  ClOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

proc put*(w: var BitWriter, value, nbits: int) =
  ## Appends `nbits` bits of `value`, least significant first (header fields, extra bits).
  w.acc = w.acc or (value.uint64 shl w.n)
  w.n += nbits
  while w.n >= 8:
    w.bytes.add (w.acc and 0xFF).byte
    w.acc = w.acc shr 8
    w.n -= 8

proc putCode*(w: var BitWriter, code, nbits: int) =
  ## Appends a Huffman code, most significant bit first.
  for i in countdown(nbits - 1, 0):
    w.put((code shr i) and 1, 1)

proc align*(w: var BitWriter) =
  if w.n > 0:
    w.put(0, 8 - w.n)

proc finish*(w: var BitWriter): seq[byte] =
  w.align()
  result = w.bytes

proc codesOf*(lens: openArray[int]): seq[int] =
  ## The canonical codes of code lengths.
  var count: array[17, int]
  for l in lens:
    inc count[l]
  count[0] = 0
  var next: array[17, int]
  var code = 0
  for l in 1 .. 15:
    code = (code + count[l - 1]) shl 1
    next[l] = code
  result = newSeq[int](lens.len)
  for i, l in lens:
    if l > 0:
      result[i] = next[l]
      inc next[l]

proc lengthsOf(freq: openArray[int], limit: int): seq[int] =
  ## Huffman code lengths of at most `limit` bits, at least two symbols used.
  var f = @freq
  var used = 0
  for x in f:
    if x > 0:
      inc used
  var i = 0
  while used < 2 and i < f.len:
    if f[i] == 0:
      f[i] = 1
      inc used
    inc i
  while true:
    var weight: seq[int]
    var parent: seq[int]
    var active: seq[int]
    for s in 0 ..< f.len:
      if f[s] > 0:
        active.add weight.len
      weight.add f[s]
      parent.add -1
    while active.len > 1:
      active.sort(
        proc(a, b: int): int =
          cmp(weight[a], weight[b])
      )
      let a = active[0]
      let b = active[1]
      weight.add weight[a] + weight[b]
      parent.add -1
      parent[a] = weight.len - 1
      parent[b] = weight.len - 1
      active = active[2 .. ^1]
      active.add weight.len - 1
    result = newSeq[int](f.len)
    var tooLong = false
    for s in 0 ..< f.len:
      if f[s] > 0:
        var d = 0
        var at = s
        while parent[at] >= 0:
          at = parent[at]
          inc d
        result[s] = d
        tooLong = tooLong or d > limit
    if not tooLong:
      return
    for x in f.mitems:
      if x > 0:
        x = x div 2 + 1

proc tokenize*(data: openArray[byte]): seq[Token] =
  ## Greedy LZ77 with a one-slot hash table.
  var head = newSeq[int](1 shl 15)
  for h in head.mitems:
    h = -1
  var i = 0
  while i < data.len:
    var best = 0
    var bestDist = 0
    if i + 3 <= data.len:
      let h =
        ((data[i].int shl 10) xor (data[i + 1].int shl 5) xor data[i + 2].int) and 0x7FFF
      let c = head[h]
      head[h] = i
      if c >= 0 and i - c <= 32768:
        var n = 0
        while n < 258 and i + n < data.len and data[c + n] == data[i + n]:
          inc n
        if n >= 3:
          best = n
          bestDist = i - c
    if best >= 3:
      result.add Token(value: best, dist: bestDist)
      i += best
    else:
      result.add Token(value: data[i].int)
      inc i

proc lenSym(n: int): int =
  result = 28
  while LenBase[result] > n:
    dec result

proc distSym(d: int): int =
  result = 29
  while DistBase[result] > d:
    dec result

proc putTokens(
    w: var BitWriter, tokens: openArray[Token], litLens, distLens: openArray[int]
) =
  let lc = codesOf(litLens)
  let dc = codesOf(distLens)
  for t in tokens:
    if t.dist == 0:
      w.putCode(lc[t.value], litLens[t.value])
    else:
      let ls = lenSym(t.value)
      w.putCode(lc[257 + ls], litLens[257 + ls])
      w.put(t.value - LenBase[ls], LenExtra[ls])
      let ds = distSym(t.dist)
      w.putCode(dc[ds], distLens[ds])
      w.put(t.dist - DistBase[ds], DistExtra[ds])
  w.putCode(lc[256], litLens[256])

proc fixedLens(): seq[int] =
  for i in 0 ..< 288:
    result.add (if i < 144: 8 elif i < 256: 9 elif i < 280: 7 else: 8)

proc putStored*(w: var BitWriter, data: openArray[byte], final: bool) =
  ## One stored block (at most 65535 bytes).
  doAssert data.len <= 65535
  w.put(ord(final), 1)
  w.put(0, 2)
  w.align()
  w.put(data.len, 16)
  w.put(data.len xor 0xFFFF, 16)
  for b in data:
    w.put(b.int, 8)

proc putFixed*(w: var BitWriter, tokens: openArray[Token], final: bool) =
  ## One fixed-Huffman block of `tokens`.
  w.put(ord(final), 1)
  w.put(1, 2)
  w.putTokens(tokens, fixedLens(), repeat(5, 32))

proc putDynamic*(w: var BitWriter, tokens: openArray[Token], final: bool) =
  ## One dynamic-Huffman block of `tokens`.
  var lf = newSeq[int](286)
  var df = newSeq[int](30)
  lf[256] = 1
  for t in tokens:
    if t.dist == 0:
      inc lf[t.value]
    else:
      inc lf[257 + lenSym(t.value)]
      inc df[distSym(t.dist)]
  let ll = lengthsOf(lf, 15)
  var dd = newSeq[int](30)
  for d in df:
    if d > 0:
      dd = lengthsOf(df, 15)
      break
  var hlit = 286
  while hlit > 257 and ll[hlit - 1] == 0:
    dec hlit
  var hdist = 30
  while hdist > 1 and dd[hdist - 1] == 0:
    dec hdist
  var all = ll[0 ..< hlit] & dd[0 ..< hdist]
  # run-length coding of the lengths with 16, 17 and 18
  var syms: seq[(int, int, int)] # symbol, extra value, extra bits
  var i = 0
  while i < all.len:
    var run = 1
    while i + run < all.len and all[i + run] == all[i]:
      inc run
    if all[i] == 0 and run >= 3:
      let r = min(run, 138)
      syms.add (if r >= 11: (18, r - 11, 7) else: (17, r - 3, 3))
      i += r
    elif all[i] != 0 and run >= 4:
      syms.add (all[i], 0, 0)
      let r = min(run - 1, 6)
      syms.add (16, r - 3, 2)
      i += 1 + r
    else:
      syms.add (all[i], 0, 0)
      inc i
  var cf = newSeq[int](19)
  for s in syms:
    inc cf[s[0]]
  let cl = lengthsOf(cf, 7)
  var hclen = 19
  while hclen > 4 and cl[ClOrder[hclen - 1]] == 0:
    dec hclen
  w.put(ord(final), 1)
  w.put(2, 2)
  w.put(hlit - 257, 5)
  w.put(hdist - 1, 5)
  w.put(hclen - 4, 4)
  for k in 0 ..< hclen:
    w.put(cl[ClOrder[k]], 3)
  let cc = codesOf(cl)
  for s in syms:
    w.putCode(cc[s[0]], cl[s[0]])
    w.put(s[1], s[2])
  w.putTokens(tokens, ll, dd)

proc adlerBytes*(data: openArray[byte]): array[4, byte] =
  var a = 1'u32
  var b = 0'u32
  for value in data:
    a = (a + value.uint32) mod 65521
    b = (b + a) mod 65521
  result = [(b shr 8).byte, b.byte, (a shr 8).byte, a.byte]

proc zlibWrap*(raw: seq[byte], data: openArray[byte]): seq[byte] =
  ## `raw` behind a zlib header, with the Adler-32 of `data` after it.
  result = @[0x78'u8, 0x9C] & raw & @(adlerBytes(data))

proc deflateStored*(data: openArray[byte]): seq[byte] =
  ## Raw deflate: stored blocks of up to 65535 bytes (one empty block for no data).
  var w = BitWriter()
  var i = 0
  while true:
    let n = min(65535, data.len - i)
    # No data may have no storage to take a view of. `nim asan` guards this: seen to
    # fail in tinflate and tgrowing with the branch taken out.
    if n == 0:
      w.putStored([], true)
    else:
      w.putStored(data.toOpenArray(i, i + n - 1), i + n >= data.len)
    i += n
    if i >= data.len:
      break
  result = w.finish()

proc deflateFixed*(data: openArray[byte]): seq[byte] =
  var w = BitWriter()
  w.putFixed(tokenize(data), true)
  result = w.finish()

proc deflateDynamic*(data: openArray[byte]): seq[byte] =
  var w = BitWriter()
  w.putDynamic(tokenize(data), true)
  result = w.finish()

proc zlibStored*(data: openArray[byte]): seq[byte] =
  zlibWrap(deflateStored(data), data)

proc zlibFixed*(data: openArray[byte]): seq[byte] =
  zlibWrap(deflateFixed(data), data)

proc zlibDynamic*(data: openArray[byte]): seq[byte] =
  zlibWrap(deflateDynamic(data), data)
