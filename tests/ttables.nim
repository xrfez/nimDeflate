## The decoder's tables (`nimDeflate/hufftables` and their use in `nimDeflate/inflate`):
## streams whose longest codes have every length, decoded with the unfilled entries
## poisoned; a table used before against a new one; and the longest match met with every
## count of bits in hand. The other checks of the decoder are in `tinflate`.
##
## The first-level tables hold as many entries as the longest code needs. With their size
## not capped at 10 bits, `index 1024 not in 0 .. 1023` in `tinflate` and `ttables`. With
## entries past the right mask written or cleared in `build`, `ttables` failed "fast filled
## past the mask" or "wide filled past the mask". With `SymbolBits` one bit
## smaller, `longestSymbols` (`ttables`) failed: `isTruncated` against the `isOk` of the reference.
## `rd.cnt < n - 1` in `getBits` or `rd.cnt < 6` in `readDynamic` failed `tinflate` alike.
##
## `build` clears a table only where no code writes an entry that a lookup reaches, and under
## `nim asan` it first fills the table with wrong entries (taken out, "wide filled past the
## mask" fails there).
##
## Faults, each planted alone. An ordinary run fails `reusedTables` here for `build` without
## `reset h.count`, without the clearing (of `fast`, of `wide`, or for either half of its
## condition), without `h.fast[0] = 0`, `h.wide[0] = 0` or `h.mask = 0`, with a mask of 1023
## whatever the set or one bit too large, and with `wide` one entry short. It fails
## `sameResults` with entries of `wide` one bit longer than their codes, and an expected
## `isBadCode` of `tinflate` without `h.sparse = true`. For a mask of 1023 in `decodeSym`, as
## `litMask` and as `distMask`, and for a block refused when `fast[mask + 1]` is not 0 after
## the literal or the code-length table, it fails `roundTrip` of `tinflate` (in the decoder
## in pieces: tpieces and tpieceblocks). `nim asan` does not compile the first, misses `h.sparse`
## (the wrong entry is right there), and fails `sameResults` (both files call it),
## `roundTrip` or "distance mask is not its longest code" (here) for the others; the read in
## pieces fails tpieces, tpieceblocks and tpiecegzip.

import std/[assertions, sequtils]
import nimDeflate/hufftables
import nimDeflate/inflate {.all.}
from nimDeflate/private/inflatekernel import Reader, getBits
import utils/[bytefixtures, deflatewrite, inflatecheck]
from utils/inflateref import nil

proc chainLens(symbols: openArray[int], longest, n: int): seq[int] =
  ## Code lengths 1, 2, 3 .. `longest`, `longest` for the first `longest + 1` symbols: a
  ## complete set whose longest code has exactly `longest` bits.
  result = newSeq[int](n)
  for i in 0 .. longest:
    result[symbols[i]] = min(i + 1, longest)

func longestCode(lens: openArray[int]): int =
  ## The longest code in `lens`, or 0 when the set has none.
  result = 0
  for length in lens:
    if length > result:
      result = length

proc chainStream(
    rng: var Lcg, longest: int, distLens: seq[int]
): tuple[raw: seq[byte], litLongest, distLongest: int] =
  ## A raw dynamic block with literal and length codes of up to `longest` bits and the
  ## distance codes `distLens`, using each code it has. Matches use the distances there
  ## are only when there is a length code; with a longest code of 1 bit the stream has
  ## one literal and the end. Hands back the longest code made for each set, 0 for none.
  const symbols =
    [97, 256, 257, 98, 270, 99, 265, 100, 284, 101, 0, 258, 102, 255, 285, 103]
  let lens = chainLens(symbols, longest, 286)
  let codes = codesOf(lens)
  let distCodes = codesOf(distLens)
  let distances = toSeq(0 ..< distLens.len).filterIt(distLens[it] > 0)
  let usable =
    symbols[0 .. longest].filterIt(it < 256 or (it > 256 and distances.len > 0))
  var w = BitWriter()
  w.dynamicHeader(lens, distLens)
  for i in 0 ..< 556:
    # 256 literals first: then no distance used here reaches before the start
    let sym =
      if i < 256:
        97
      else:
        usable[rng.next() mod usable.len]
    w.putCode(codes[sym], lens[sym])
    if sym > 256:
      let lenBits = LenExtra[sym - 257].int
      w.put(rng.next() mod (1 shl lenBits), lenBits)
      let d = distances[rng.next() mod distances.len]
      w.putCode(distCodes[d], distLens[d])
      w.put(rng.next() mod (1 shl DistExtra[d].int), DistExtra[d].int)
  w.putCode(codes[256], lens[256])
  result =
    (raw: w.finish(), litLongest: longestCode(lens), distLongest: longestCode(distLens))

proc checkUnfilled(h: Huff, fast: uint16, wide: uint32) =
  ## The entries past the mask of a table just built hold what they held before, `fast`
  ## and `wide`, or in the sanitizer build the wrong entries that `build` starts from.
  const sanitized = defined(nimDeflateSanitize)
  for j in h.mask.int + 1 ..< h.fast.len:
    doAssert h.fast[j] == (if sanitized: 1'u16 else: fast), "fast filled past the mask"
    doAssert h.wide[j] == (if sanitized: 0xAA0101'u32 else: wide),
      "wide filled past the mask"

proc poisoned(raw, want: openArray[byte], litLongest, distLongest: int) =
  ## Decodes the dynamic block `raw` with every table entry that `build` left unfilled
  ## overwritten by a valid one of one bit: the output shows if one is ever read.
  ## The longest codes are the generator's, not the decoder's masks: a table filled out
  ## to 10 bits would otherwise poison nothing and still pass.
  var rd = Reader()
  var lit, dist: Huff
  var header: int
  doAssert rd.getBits(raw, 3, header)
  doAssert readDynamic(raw, rd, lit, dist) == isOk
  doAssert lit.mask.int == (1 shl min(litLongest, 10)) - 1,
    "literal mask is not its longest code"
  doAssert dist.mask.int == (1 shl min(distLongest, 10)) - 1,
    "distance mask is not its longest code"
  lit.checkUnfilled(0, 0)
  dist.checkUnfilled(0, 0)
  for j in lit.mask.int + 1 ..< lit.fast.len:
    lit.fast[j] = (90 shl 4) or 1
    lit.wide[j] = (90 shl 16) or KindLiteral or 1
  for j in dist.mask.int + 1 ..< dist.fast.len:
    dist.fast[j] = 1
    dist.wide[j] = (1 shl 16) or 1
  var dst = newSeq[byte](want.len + 300)
  var o = 0
  let st = inflateCodes(raw, rd, dst.toOpenArray(0, dst.high), dst.len, o, 0, lit, dist)
  doAssert st == isOk and dst.toOpenArray(0, o - 1) == want,
    "an unfilled entry was read"

proc reusedTables() =
  ## A table that held anything before gives the lookups of a new one.
  const Garbage = 0xFFFF'u16
  let sets = {
    "short codes": chainLens(toSeq(0 .. 7), 7, 30),
    "long codes": chainLens(toSeq(0 .. 15), 15, 30),
    "one code": @[0, 1, 0],
    "no code": @[0, 0, 0],
  }
  for (name, lens) in sets:
    for codeSet in [csLiterals, csDistances]:
      var fresh = Huff()
      var used = Huff(mask: 1023, sparse: lens.countIt(it > 0) > 1)
      for entry in used.count.mitems:
        entry = Garbage
      for entry in used.symbol.mitems:
        entry = Garbage
      for j in 0 ..< used.fast.len:
        used.fast[j] = 1
        used.wide[j] = 1
      let bytes = lens.mapIt(it.uint8)
      doAssert fresh.build(bytes, codeSet), name & ": a new table is refused"
      doAssert used.build(bytes, codeSet), name & ": a used table is refused"
      used.checkUnfilled(1, 1)
      let last = fresh.mask.int
      let codes = lens.countIt(it > 0)
      doAssert used.mask == fresh.mask, name & ": mask differs in a used table"
      doAssert used.count == fresh.count and used.sparse == fresh.sparse and
        used.symbol[0 ..< codes] == fresh.symbol[0 ..< codes] and
        used.fast[0 .. last] == fresh.fast[0 .. last] and
        used.wide[0 .. last] == fresh.wide[0 .. last],
        name & ": an entry differs in a used table"

proc longestSymbols() =
  ## A match of 48 bits, the most there can be, met with every count of bits that the
  ## careful loop can hold: each literal of one bit before it takes one more away.
  let lens = chainLens(
    [97, 285, 256, 98, 99, 100, 101, 102, 103, 104, 105, 106, 107, 108, 109, 284],
    MaxBits,
    286,
  )
  let distLens =
    chainLens([0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 29], MaxBits, 30)
  let codes = codesOf(lens)
  let distCodes = codesOf(distLens)
  for literals in 0 .. 63:
    var w = BitWriter()
    w.dynamicHeader(lens, distLens)
    w.putCode(codes[97], lens[97])
    for _ in 0 ..< 128: # so far that the longest distance is valid
      w.putCode(codes[285], lens[285])
      w.putCode(distCodes[0], distLens[0])
    # less than 258 bytes of room from here on: the fast loop does not run
    for _ in 0 ..< literals:
      w.putCode(codes[97], lens[97])
    w.putCode(codes[284], lens[284])
    w.put(0, 5) # 227 bytes
    w.putCode(distCodes[29], distLens[29])
    w.put(8191, 13)
    w.putCode(codes[256], lens[256])
    let size = 1 + 128 * 258 + literals + 227
    let status = sameResults(w.finish(), size, literals, raw = true)
    doAssert status == isOk,
      "a match of 48 bits after " & $literals & " literals: " & $status

proc main*() =
  reusedTables()
  longestSymbols()
  block longest_code_of_each_length:
    var rng = Lcg(s: 15)
    # no distance code, the lone one of one bit, then a longest one of 1 to 15 bits
    var distSets = @[@[0], @[1]]
    for longest in 1 .. 15:
      distSets.add chainLens(toSeq(0 .. 15), longest, 16)
    for longest in 1 .. 15:
      for distLens in distSets:
        let (raw, litLongest, distLongest) = chainStream(rng, longest, distLens)
        var data = newSeq[byte](100_000)
        data.setLen inflateref.inflateRawInto(raw, data).written
        for size in [data.len, data.len - 1, data.len + 300]:
          let expected =
            if size < data.len:
              isTooLong
            elif size > data.len:
              isTooShort
            else:
              isOk
          doAssert sameResults(raw, size, size, true) == expected
          doAssert sameResults(zlibWrap(raw, data), size, size, false) == expected
          var bad = raw
          bad[rng.next() mod bad.len] = byte(rng.next())
          discard sameResults(bad, size, size, true)
          discard sameResults(raw[0 ..< rng.next() mod raw.len], size, size, true)
        poisoned(raw, data, litLongest, distLongest)
  echo "ttables: ok"

when isMainModule:
  main()
