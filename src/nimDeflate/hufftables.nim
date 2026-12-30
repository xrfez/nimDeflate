## Builds the Huffman decoding tables for dynamic and fixed Deflate blocks.

import std/bitops

const
  FastBits = 10 ## the most bits a first-level table is indexed with
  MaxBits* = 15 ## the maximum Deflate code length in bits
  KindMask* = 0x300'u32 ## in a `wide` entry: what the first-level code is
  KindLiteral* = 0x100'u32
  KindLength* = 0x200'u32

type
  CodeSet* = enum ## Which of a dynamic block's three code sets a table is for.
    csLengths ## the code lengths of the other two
    csLiterals ## literals, match lengths and the end of block
    csDistances

  Huff* = object ## The lookup tables for one Huffman code set.
    count*: array[MaxBits + 1, uint16] ## how many codes there are of each length
    symbol*: array[288, uint16]
      ## the symbols that have a code, in order of code length. Only as many entries
      ## as there are codes are set.
    mask*: uint64
      ## the bits that index `fast` and `wide`: as many as the longest code has,
      ## `FastBits` at most, none without a code. Only the entries up to `mask` are
      ## filled. Every lookup is masked with it, so the others are never read.
    fast*: array[1 shl FastBits, uint16] ## symbol shl 4 or length; 0: not here
    sparse*: bool ## no code, or one code of one bit: any other pattern is invalid
    wide*: array[1 shl FastBits, uint32]
      ## for the fast loop, see `wideEntry`. Not set in a table for `csLengths`.

const
  LenBase* = [
    3'u16, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83,
    99, 115, 131, 163, 195, 227, 258,
  ]
  LenExtra* = [
    0'u8, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5,
    5, 0,
  ]
  DistBase* = [
    1'u16, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769,
    1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577,
  ]
  DistExtra* = [
    0'u8, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11,
    12, 12, 13, 13,
  ]

when defined(nimDeflateSanitize):
  proc fillWrong(h: var Huff) =
    # The sanitizer run alone starts every table from wrong entries, each one valid to
    # read: a lookup of an entry that `build` did not set then gives a
    # wrong result nearly always (symbol 0 in one bit is right by chance in a few small
    # codes), which the tests see, in any block and in either decoder.
    for entry in h.count.mitems:
      entry = 0xFFFF
    for entry in h.symbol.mitems:
      entry = 0xFFFF
    for j in 0 ..< h.fast.len:
      h.fast[j] = 1 # symbol 0 in one bit
      h.wide[j] = (0xAA'u32 shl 16) or KindLiteral or 1 # the literal 0xAA in one bit
    h.mask = 1023
    h.sparse = true

func reversedCodes(): array[1 shl FastBits, uint16] =
  for code in 0 ..< result.len:
    result[code] = reverseBits(code.uint16) shr (16 - FastBits)

const Reversed = reversedCodes()
  ## each code of `FastBits` bits with its first bit last, as the stream holds it. A
  ## shorter code's bits are the upper ones of its entry.

func wideEntry(sym, length: int, codes: CodeSet): uint32 {.inline.} =
  ## The entry of `wide` for a code of `length` bits, so that the fast loop needs one
  ## lookup for a symbol and what it means. Bits 0 to 3: the code's length; 4 to 7: the
  ## extra bits; 8 and 9: the kind (a literal, a match length; for a distance not used);
  ## 16 to 31: the literal, or the base length or distance.
  ## An entry of 0 is a pattern the fast loop leaves to the careful loop: no code of
  ## this table, a long code, the end of block or a symbol that has no meaning.
  result = 0
  if codes == csDistances:
    if sym < DistBase.len:
      result =
        length.uint32 or (DistExtra[sym].uint32 shl 4) or (DistBase[sym].uint32 shl 16)
  elif sym < 256:
    result = length.uint32 or KindLiteral or (sym.uint32 shl 16)
  elif sym >= 257 and sym - 257 < LenBase.len:
    result =
      length.uint32 or (LenExtra[sym - 257].uint32 shl 4) or KindLength or
      (LenBase[sym - 257].uint32 shl 16)

proc build*(h: var Huff, lens: openArray[uint8], codes: CodeSet): bool {.inline.} =
  ## Builds the decoding tables for the code lengths `lens`. False when the set
  ## is over-subscribed or incomplete, but for one code of one bit: the distance code of
  ## RFC 1951 or a lone end of block. For the code lengths that is refused as well.
  ## What `h` held before does not matter, so it may be uninitialised. After false it
  ## must not be used.
  when defined(nimDeflateSanitize):
    h.fillWrong
  # Only what a lookup can reach is reset. Clearing all of `h`, nearly 7 KB for each
  # of a block's three tables, took a tenth of the time of a 128-byte stream.
  reset h.count
  for l in lens:
    # No length is over 15: it is three bits, a symbol under 16 or a copy of one. The
    # mask only spares the bounds check.
    inc h.count[l and 15]
  if h.count[0].int == lens.len:
    # no codes at all: nothing decodes
    h.sparse = true
    h.mask = 0
    h.fast[0] = 0
    h.wide[0] = 0
    return true
  var left = 1
  for l in 1 .. MaxBits:
    left = left * 2 - h.count[l].int
    if left < 0:
      return false
  let single = lens.len - h.count[0].int == 1 and h.count[1] == 1
  if left > 0 and (codes == csLengths or not single):
    return false
  h.sparse = left > 0
  var longest = MaxBits
  while h.count[longest] == 0:
    dec longest
  let size = 1 shl min(longest, FastBits)
  h.mask = uint64(size - 1)
  # The codes of a complete set take every pattern. Only a set with a gap, or with codes
  # too long for this level, leaves entries that no code writes.
  if h.sparse or longest > FastBits:
    for j in 0 ..< size:
      h.fast[j] = 0
      h.wide[j] = 0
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
        let entry = uint16((sym shl 4) or l)
        let wide = wideEntry(sym, l, codes)
        var j = Reversed[c].int shr (FastBits - l)
        while j < size:
          h.fast[j] = entry
          if codes != csLengths:
            h.wide[j] = wide
          j += 1 shl l
  result = true

func fixedSets(): (Huff, Huff) =
  var lens: array[288, uint8]
  for i in 0 ..< 288:
    lens[i] = (if i < 144: 8'u8 elif i < 256: 9 elif i < 280: 7 else: 8)
  doAssert result[0].build(lens, csLiterals)
  # 32 codes of 5 bits, complete; symbols 30 and 31 are refused when they come up
  var dl32: array[32, uint8]
  for i in 0 ..< 32:
    dl32[i] = 5
  doAssert result[1].build(dl32, csDistances)

const
  FixedSets = fixedSets() ## built once, at compile time
  FixedLit* = FixedSets[0]
  FixedDist* = FixedSets[1]
