## The inflate reader (`nimDeflate/inflate`): streams made by the test writer
## (stored, fixed and dynamic blocks, patterned and random data, matches at
## distance 1 and 32768 and length 258, empty blocks, many blocks) decode to
## what was written; streams made by hand for each block type; and every
## refusal named by its status, none of them a crash and none writing past
## the buffer (a guard of bytes after the buffer is checked each time): a bad
## header or a dictionary, a block of type 3, a stored block whose check
## differs, over-subscribed and incomplete code sets (code lengths, literal
## and distance), a repeat with nothing to repeat or past the table, symbols
## 286 and 30, a distance before the start, input cut at every byte, a wrong
## Adler-32, output one byte too long and one too short, bytes after the
## checksum, a stream decoding to 100 MB into a 1 KB buffer (refused with no
## allocation), and many thousands of random and damaged streams.
##
## A differential test sets the decoder against `utils/inflateref`, a frozen copy of the
## byte-at-a-time decoder: streams of every block type over random, repetitive, text-like
## and long-run data, then damaged, cut and random streams, into buffers smaller, equal
## and larger than the true size and filled with a pattern, as zlib and as raw deflate,
## input and output in allocations of exactly their size (an address sanitizer
## then sees a read or write past either).
## Status, both counts and every byte of the buffer (and of the guard behind it) must be
## equal. The growing form decodes each input again, limited to the buffer's size.
## `-d:inflateDiffInputs=N` runs N inputs (the suite runs a few seconds' worth).
##
## Seen to fail: with the over-subscription test in `build` taken out, the
## three sets of ones were taken ("over-subscribed code lengths: isOk");
## with the end of `inflateCodes` allowing a match past `dst.len`, or with the
## distance check `d > o` dropped, an index defect (in a danger build, "wrote past
## the buffer" and the assertion expecting `isBadDistance`); with the Adler-32
## comparison dropped, "wrong Adler-32 must be refused"; with its batches no longer
## bounded at 5552 bytes, "fixed Adler-32 vector"; without the last `setLen` of the
## growing form, "growing zlib differs from fixed". Omitting either fixed stored
## bound raised an index defect.
## A cut checksum that gives `isTruncated` again fails `r.status == isNoChecksum`
## ("cut checksum gave isTruncated for buffer size 0"). `describe(isNoChecksum)`
## and `describe(isBadChecksum)` fail to compile with the old status names.
## The zlib-only header message also failed the description check.
##
## The first-level tables hold as many entries as the longest code needs. With the lookup
## of `decodeSym` masked to 10 bits whatever the set, a stream with one distance code of
## one bit gave `isBadCode`. With either mask of `fastCodes` so widened, "an unfilled entry
## was read". With the size of the tables not capped at 10 bits, an index defect. Taking
## any checksum for an empty output failed "wrong checksum of no bytes".
## With `build` filling all 1024 entries and a mask of 1023 for every set that has a
## code, the check against the generator's longest code failed.
## Keeping the mask but filling all 1024 entries in `build` or `buildWide` failed
## "build filled past the mask" or "buildWide filled past the mask", respectively.
##
## The Adler-32 tests failed with a 5553-byte batch, with the cap removed, with
## the batch tail skipped, and with each lane weighted one less. Removing the
## kernel's length assertion let a partial step through. Skipping normalization
## in the short continuation loop changed the checksum across a split.
##
## Runs alone: one check measures time

import nimDeflate
import std/[assertions, sequtils, times]
import nimDeflate/adler32 {.all.}
from nimDeflate/deflate import deflate
import nimDeflate/hufftables
import nimDeflate/inflate {.all.}
from nimDeflate/private/inflatekernel import Reader, getBits
import utils/[deflatewrite, inflateprobe]
from utils/inflateref import nil

const Guard = 64

proc decode(
    z: openArray[byte], size: int, guardOk: var bool
): (InflateResult, seq[byte]) =
  var mem = newSeq[byte](size + Guard)
  for i in size ..< mem.len:
    mem[i] = 0xA5
  var res: InflateResult
  if size > 0:
    res = inflateInto(z, mem.toOpenArray(0, size - 1))
  else:
    var empty: seq[byte]
    res = inflateInto(z, empty)
  for i in size ..< mem.len:
    if mem[i] != 0xA5:
      guardOk = false
  mem.setLen(size)
  result = (res, mem)

proc status(z: openArray[byte], size: int): InflateStatus =
  var g = true
  let (r, _) = decode(z, size, g)
  doAssert g, "wrote past the buffer"
  doAssert r.written <= size
  result = r.status

type Lcg = object
  s: uint64

proc next(r: var Lcg): int =
  r.s = r.s * 6364136223846793005'u64 + 1442695040888963407'u64
  result = int(r.s shr 33)

proc randomBytes(n: int, seed: uint64, range = 256): seq[byte] =
  var r = Lcg(s: seed)
  result = newSeq[byte](n)
  for b in result.mitems:
    b = byte(r.next() mod range)

proc patterned(n: int): seq[byte] =
  result = newSeq[byte](n)
  for i in 0 ..< n:
    result[i] = byte((i * 7 + i div 13) and 0x3F)

proc bytesOf(s: string): seq[byte] =
  for c in s:
    result.add c.byte

proc roundTrip(data: seq[byte]) =
  for kind in 0 .. 2:
    if kind > 0 or data.len < 200_000:
      let z =
        case kind
        of 0:
          zlibStored(data)
        of 1:
          zlibFixed(data)
        else:
          zlibDynamic(data)
      var g = true
      let (r, back) = decode(z, data.len, g)
      doAssert r.status == isOk, "kind " & $kind & " of " & $data.len & ": " & $r.status
      doAssert r.written == data.len and r.used == z.len
      doAssert g and back == data, "kind " & $kind & " of " & $data.len & " differs"
      let grown = inflate(z, int.high)
      doAssert grown.status == r.status and grown.used == r.used and grown.data == back,
        "growing zlib differs from fixed"
      let raw = z.toOpenArray(2, z.len - 5).inflateRaw(int.high)
      doAssert raw.status == isOk and raw.used == z.len - 6 and raw.data == back,
        "growing raw differs from fixed"

proc dynamicHeader(w: var BitWriter, litLens, distLens: openArray[int], final = true) =
  ## A dynamic block header writing every length with a 4-bit code for 0..15.
  w.put(ord(final), 1)
  w.put(2, 2)
  w.put(litLens.len - 257, 5)
  w.put(distLens.len - 1, 5)
  w.put(19 - 4, 4)
  for k in 0 ..< 19:
    let sym = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15][k]
    w.put((if sym < 16: 4 else: 0), 3)
  for l in litLens:
    w.putCode(l, 4)
  for l in distLens:
    w.putCode(l, 4)

proc litLens(special: openArray[(int, int)], n = 259): seq[int] =
  result = newSeq[int](n)
  for (s, l) in special:
    result[s] = l

const DiffInputs {.intdefine: "inflateDiffInputs".} = 4_000

proc skewed(rng: var Lcg): int =
  ## A byte value with a few common and many rare ones, so that Huffman codes grow
  ## past the first-level table.
  var v = rng.next() mod 256
  while rng.next() mod 3 != 0 and v > 1:
    v = v div 2
  result = (v + 3 * (rng.next() mod 2)) and 255

proc makeTokens(rng: var Lcg, data: var seq[byte], count, style: int): seq[Token] =
  ## `count` tokens of literals and valid matches against `data` (which grows), in a
  ## style: 0 random bytes, 1 skewed bytes, 2 text-like, 3 long runs and long matches.
  for _ in 0 ..< count:
    let pick = rng.next() mod 100
    let wantMatch = data.len > 0 and pick < [30, 45, 60, 85][style]
    if wantMatch:
      var d = 1
      case rng.next() mod 4
      of 0:
        d = 1 + rng.next() mod min(data.len, 8)
      of 1:
        d = 1 + rng.next() mod min(data.len, 64)
      of 2:
        d = 1 + rng.next() mod min(data.len, 1024)
      else:
        d = 1 + rng.next() mod min(data.len, 32768)
      var n = 3 + rng.next() mod 12
      case rng.next() mod 6
      of 0:
        n = 3 + rng.next() mod 256
      of 1:
        n = 258
      of 2:
        n = 8 + rng.next() mod 20
      else:
        discard
      if style == 3 and rng.next() mod 2 == 0:
        n = 258
      result.add Token(value: n, dist: d)
      for _ in 0 ..< n:
        data.add data[data.len - d]
    else:
      var b = 0
      case style
      of 0:
        b = rng.next() mod 256
      of 1:
        b = skewed(rng)
      of 2:
        b = (if rng.next() mod 6 == 0: 10
        else: 97 + rng.next() mod 12)
      else:
        b = (if rng.next() mod 20 == 0: rng.next() mod 256 else: 0)
      result.add Token(value: b)
      data.add b.byte

proc makeStream(rng: var Lcg, data: var seq[byte]): seq[byte] =
  ## A raw deflate stream of one to five blocks of mixed types, and the data it gives.
  data = @[]
  var w = BitWriter()
  let blocks = 1 + rng.next() mod 5
  let big = rng.next() mod 40 == 0
  for k in 0 ..< blocks:
    let final = k == blocks - 1
    case rng.next() mod 4
    of 0:
      let n = rng.next() mod 300
      let chunk = randomBytes(n, uint64(rng.next()), 1 + rng.next() mod 256)
      w.putStored(chunk, final)
      data.add chunk
    of 1:
      w.putFixed(
        makeTokens(rng, data, rng.next() mod (if big: 4000 else: 300), rng.next() mod 4),
        final,
      )
    else:
      w.putDynamic(
        makeTokens(
          rng, data, 1 + rng.next() mod (if big: 12000 else: 700), rng.next() mod 4
        ),
        final,
      )
  result = w.finish()

proc filled(size, seed: int, guard: int): seq[byte] =
  ## `newSeq` allocates exactly `size + guard` bytes (no spare capacity), so that the
  ## address sanitizer sees a read or write one byte past it when `guard` is 0.
  result = newSeq[byte](size + guard)
  for i in 0 ..< result.len:
    result[i] = byte((i * 131 + seed) and 0xFF)

proc sameResults(z: openArray[byte], size, seed: int, raw: bool): InflateStatus =
  ## Both decoders on `z` into buffers of `size` (a third of the time with `Guard`
  ## bytes behind them, otherwise exactly `size`), the same pattern in each:
  ## everything must come out equal. The input is copied into an allocation of exactly
  ## its length first, so that a read past it is not hidden by spare capacity.
  var zs = newSeq[byte](z.len)
  for i in 0 ..< z.len:
    zs[i] = z[i]
  let guard = if seed mod 3 == 0: Guard else: 0
  var a = filled(size, seed, guard)
  var b = filled(size, seed, guard)
  let ra =
    if raw:
      inflateRawInto(zs, a.toOpenArray(0, size - 1))
    else:
      inflateInto(zs, a.toOpenArray(0, size - 1))
  let rb =
    if raw:
      inflateref.inflateRawInto(zs, b.toOpenArray(0, size - 1))
    else:
      inflateref.inflateInto(zs, b.toOpenArray(0, size - 1))
  doAssert ord(ra.status) == ord(rb.status) and ra.written == rb.written and
    ra.used == rb.used,
    "raw " & $raw & " size " & $size & ": " & $ra & " against " & $rb
  doAssert a == b,
    "raw " & $raw & " size " & $size & " status " & $ra.status & " written " &
      $ra.written & ": the buffers differ"
  checkGrowing(zs, ra, a.toOpenArray(0, size - 1), not raw)
  result = ra.status

proc differential(inputs: int): int =
  ## Runs `inputs` comparisons; returns how many different statuses were seen.
  var rng = Lcg(s: 20261129)
  var seen: set[InflateStatus]
  var done = 0
  while done < inputs:
    var data: seq[byte]
    let raw = makeStream(rng, data)
    let z = zlibWrap(raw, data)
    for variant in 0 ..< 12:
      var s = (if variant mod 3 == 0: raw else: z)
      let asRaw = variant mod 3 == 0
      case variant mod 6
      of 0, 1:
        discard
      of 2, 3:
        for _ in 0 ..< 1 + rng.next() mod 3:
          if rng.next() mod 2 == 0:
            s[rng.next() mod s.len] = byte(rng.next())
          else:
            s[rng.next() mod s.len] =
              s[rng.next() mod s.len] xor byte(1 shl (rng.next() mod 8))
      of 4:
        s.setLen(rng.next() mod (s.len + 1))
      else:
        if rng.next() mod 3 == 0:
          s =
            (if asRaw: @[] else: @[0x78'u8, 0x9C]) &
            randomBytes(rng.next() mod 400, uint64(rng.next()), 256)
        else:
          s.add randomBytes(1 + rng.next() mod 8, uint64(rng.next()), 256)
      let n = data.len
      for size in [n, n - 1, n + 1, n + 300, rng.next() mod (2 * n + 2), n div 2, 0]:
        if size >= 0:
          seen.incl sameResults(s, size, rng.next() and 0xFF, asRaw)
          inc done
  result = seen.card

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
  ## one literal and the end. Hands back the longest code made for each set, 0 when
  ## that set has no code, so a filled-out table is not hidden by the decoder's mask.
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

proc poisoned(raw, want: openArray[byte], litLongest, distLongest: int) =
  ## Decodes the dynamic block `raw` with every table entry that `build` left unfilled
  ## overwritten by a valid one of one bit: the output shows if one is ever read.
  ## The longest codes are the generator's, not the decoder's masks: a table filled out
  ## to 10 bits would otherwise poison nothing and still pass.
  proc checkUnfilled(h: var Huff, isDist: bool) =
    for j in h.mask.int + 1 ..< h.fast.len:
      doAssert h.fast[j] == 0, "build filled past the mask"
      h.fast[j] = 1 # a valid code so an extra iteration of buildWide leaves a trace
    h.buildWide(isDist)
    for j in h.mask.int + 1 ..< h.wide.len:
      doAssert h.wide[j] == 0, "buildWide filled past the mask"

  var rd = Reader()
  var lit, dist: Huff
  var header: int
  doAssert rd.getBits(raw, 3, header)
  doAssert readDynamic(raw, rd, lit, dist) == isOk
  doAssert lit.mask.int == (1 shl min(litLongest, 10)) - 1,
    "literal mask is not its longest code"
  doAssert dist.mask.int == (1 shl min(distLongest, 10)) - 1,
    "distance mask is not its longest code"
  checkUnfilled(lit, false)
  checkUnfilled(dist, true)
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

func adlerStep(previous: uint32, value: byte): uint32 =
  let a = ((previous and 0xFFFF) + value.uint32) mod 65521
  let b = ((previous shr 16) + a) mod 65521
  (b shl 16) or a

proc checkAdler32(data: openArray[byte], kind: string, splits = false) =
  # The fixture writer applies the RFC 1950 recurrence modulo 65521 after each byte.
  var expected = 0'u32
  for value in adlerBytes(data):
    expected = (expected shl 8) or value.uint32
  doAssert adler32(data) == expected,
    "Adler-32 mismatch for " & kind & ", length " & $data.len
  if splits:
    var previous = 1'u32
    for cut in 0 .. data.len:
      doAssert adler32Update(data.toOpenArray(cut, data.high), previous) == expected,
        "continued Adler-32 mismatch for " & kind & ", length " & $data.len & ", cut " &
          $cut
      if cut < data.len:
        previous = adlerStep(previous, data[cut])

proc checkDecoders() =
  ## The wrong decoder table in docs/limits.md rests on these results.
  ## Expecting isBadHeader for zlib in the raw column breaks the fixed-buffer check.
  const want = [
    # Rows are zlib, gzip and raw Deflate. Columns are inflate, inflateRaw and gunzip.
    [isOk, isBadStored, isBadHeader],
    [isBadHeader, isBadBlockType, isOk],
    [isBadHeader, isOk, isBadHeader],
  ]
  for level in 0 .. 9:
    for size in [0, 2, 3, 70_000]:
      var src = newSeq[byte](size)
      for i, b in src.mpairs:
        b = byte(i mod 251)
      let streams = [deflate(src, level), gzip(src, level), deflateRaw(src, level)]
      for row, stream in streams:
        var dst = newSeq[byte](size)
        doAssert inflate(stream, size).status == want[row][0]
        doAssert inflateInto(stream, dst).status == want[row][0]
        doAssert inflateRawInto(stream, dst).status == want[row][1]
        doAssert inflateRaw(stream, size).status == want[row][1]
        doAssert gunzip(stream, size).status == want[row][2]
        doAssert gunzipInto(stream, dst).status == want[row][2]

proc main*() =
  block adler_partial_step:
    doAssertRaises AssertionDefect:
      discard batchSums([1'u8])
  block adler_batch_limit:
    const Previous = 0xFFF0FFF0'u32
    let data = repeat(0xFF'u8, 5553)
    var expected = Previous
    for value in data:
      expected = adlerStep(expected, value)
    doAssert adler32Update(data, Previous) == expected,
      "continued Adler-32 batch overflow"
  block adler_batches:
    let
      size = 4 * 5552 + 32
      random = randomBytes(size, 741, 256)
      highBytes = repeat(0xFF'u8, size)
      zeros = newSeq[byte](size)
    for (data, kind) in [
      (random, "random"), (highBytes, "all 255"), (zeros, "all zero")
    ]:
      for length in 0 .. 300:
        checkAdler32(data.toOpenArray(1, length), kind, splits = true)
      for batch in 1 .. 4:
        for length in batch * 5552 - 1 .. batch * 5552 + 1:
          checkAdler32(data.toOpenArray(1, length), kind, splits = true)
    for offset in 0 ..< 32:
      # Consecutive offsets cover every alignment of a 32-byte load.
      for length in [287, 288, 289]:
        checkAdler32(
          random.toOpenArray(offset, offset + length - 1), "offset " & $offset
        )
    checkAdler32(repeat(0xFF'u8, 1 shl 20), "all 255")
  block adler:
    # Fixed RFC 1950 checksum vectors, including inputs longer than the 5552-byte batch.
    proc check(data: seq[byte], checksum: array[4, byte]) =
      let z = @[0x78'u8, 0x9C] & deflateStored(data) & @checksum
      var dst = newSeq[byte](data.len)
      doAssert inflateInto(z, dst).ok() and dst == data, "fixed Adler-32 vector"
      let written = deflate(data, 0)
      doAssert written[written.len - 4 .. ^1] == @checksum, "written Adler-32 vector"

    check(bytesOf("Wikipedia"), [0x11'u8, 0xE6, 0x03, 0x98])
    check(@[], [0'u8, 0, 0, 1])
    doAssert inflate(@[0x78'u8, 0x9C] & deflateStored([]) & @[0'u8, 0, 0, 2], 0).status ==
      isBadChecksum, "wrong checksum of no bytes"
    check(repeat(0xFF'u8, 1 shl 20), [0x8E'u8, 0x88, 0xEF, 0x11])
    check(repeat(0xFF'u8, 100_000), [0x14'u8, 0x9A, 0x30, 0x2C])
  block round_trips:
    roundTrip(@[])
    roundTrip(@[42'u8])
    roundTrip(bytesOf("abcabcabcabcabcabc"))
    roundTrip(patterned(1000))
    roundTrip(patterned(70_000)) # over one stored block
    roundTrip(newSeq[byte](50_000)) # one long run: distance 1, length 258
    roundTrip(randomBytes(3000, 1))
    roundTrip(randomBytes(80_000, 2, 4))
    roundTrip(randomBytes(300_000, 3, 256))
    let mixed = patterned(40_000) & randomBytes(5000, 4) & patterned(40_000)
    roundTrip(mixed)
  block hand_made_stored:
    var w = BitWriter()
    w.putStored(bytesOf("abc"), true)
    let z = zlibWrap(w.finish(), bytesOf("abc"))
    var g = true
    let (r, b) = decode(z, 3, g)
    doAssert r.status == isOk and b == bytesOf("abc")
  block hand_made_fixed:
    # 'a', then a match of 258 at distance 1: 259 times 'a'
    var w = BitWriter()
    w.putFixed([Token(value: 97), Token(value: 258, dist: 1)], true)
    var want = newSeq[byte](259)
    for b in want.mitems:
      b = 97
    let z = zlibWrap(w.finish(), want)
    var g = true
    let (r, b) = decode(z, 259, g)
    doAssert r.status == isOk and b == want, $r.status
  block hand_made_dynamic:
    # literals 'a' (len 1) and end of block (len 1); one distance code of one bit unused
    var w = BitWriter()
    w.dynamicHeader(litLens({97: 1, 256: 1}, 257), [0])
    w.putCode(0, 1) # 'a' is the first of the two one-bit codes (symbol 97 < 256)
    w.putCode(0, 1)
    w.putCode(1, 1) # end of block
    let z = zlibWrap(w.finish(), bytesOf("aa"))
    var g = true
    let (r, b) = decode(z, 2, g)
    doAssert r.status == isOk and b == bytesOf("aa"), $r.status
  block distance_one_bit_code:
    # the one incomplete set allowed: a single distance code of length 1
    var w = BitWriter()
    let ll = litLens({97: 2, 256: 2, 257: 2, 258: 2})
    w.dynamicHeader(ll, [1])
    w.putCode(0, 2) # 'a'
    # 97 -> code 00, 256 -> 01, 257 -> 10 (length 3), 258 -> 11
    w.putCode(2, 2) # length 3
    w.putCode(0, 1) # distance symbol 0 (distance 1)
    w.putCode(1, 2) # end
    let z = zlibWrap(w.finish(), bytesOf("aaaa"))
    var g = true
    let (r, b) = decode(z, 4, g)
    doAssert r.status == isOk and b == bytesOf("aaaa"), $r.status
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
  block rfc_corners:
    # distance 32768, length 258 and 3, empty blocks, many blocks
    let far = randomBytes(32768, 9) & randomBytes(5, 9)
    var data = far
    for i in 0 ..< 300:
      data.add data[data.len - 32768]
    var w = BitWriter()
    w.putStored([], false)
    w.putFixed([], false) # a fixed block with only an end of block
    var toks: seq[Token]
    for b in far:
      toks.add Token(value: b.int)
    toks.add Token(value: 258, dist: 32768)
    toks.add Token(value: 42, dist: 32768)
    w.putDynamic(toks, true)
    var want = far
    for _ in 0 ..< 300:
      want.add want[want.len - 32768]
    let z = zlibWrap(w.finish(), want)
    var g = true
    let (r, b) = decode(z, want.len, g)
    doAssert r.status == isOk and b == want, $r.status
    var plain = BitWriter()
    var exp: seq[byte]
    for i in 0 ..< 2000:
      plain.putStored([byte(i and 255)], false)
      exp.add byte(i and 255)
      plain.putFixed([Token(value: i and 255)], i == 1999)
      exp.add byte(i and 255)
    let zm = zlibWrap(plain.finish(), exp)
    let (rm, bm) = decode(zm, exp.len, g)
    doAssert rm.status == isOk and bm == exp, $rm.status
  block header_refusals:
    let good = zlibFixed(bytesOf("hello hello hello"))
    doAssert status(good, 17) == isOk
    var bad = good
    bad[1] = 0x9D # checksum of the header fails
    doAssert status(bad, 17) == isBadHeader
    bad = good
    bad[0] = 0x79 # method 9
    bad[1] = byte(31 - ((0x79 shl 8) mod 31)) mod 31
    doAssert status(bad, 17) == isBadHeader
    bad = good
    bad[0] = 0x88 # window too large: CINFO 8
    bad[1] = byte((31 - ((0x88 shl 8) mod 31)) mod 31)
    doAssert status(bad, 17) == isBadHeader
    bad = good
    bad[0] = 0x78 # preset dictionary
    bad[1] = 0xBB
    doAssert status(bad, 17) == isBadHeader
    doAssert status(newSeq[byte](0), 17) == isTruncated
    doAssert status([0x78'u8], 17) == isTruncated
  block block_refusals:
    var w = BitWriter()
    w.put(1, 1)
    w.put(3, 2)
    w.put(0, 29)
    doAssert status(zlibWrap(w.finish(), []), 0) == isBadBlockType
    w = BitWriter()
    w.put(1, 1)
    w.put(0, 2)
    w.align()
    w.put(5, 16)
    w.put(5, 16) # not the complement
    doAssert status(zlibWrap(w.finish(), []), 5) == isBadStored
  block table_refusals:
    # a literal/length set is complete and over-subscribed or incomplete in turn
    proc dyn(ll, dl: openArray[int]): InflateStatus =
      var w = BitWriter()
      w.dynamicHeader(ll, dl)
      w.put(0, 64)
      status(zlibWrap(w.finish(), []), 0)

    doAssert dyn(litLens({0: 1, 1: 1, 256: 1}), [0]) == isBadTable,
      "over-subscribed code lengths"
    block lone_end_of_block:
      var w = BitWriter()
      w.dynamicHeader(litLens({256: 1}), [0])
      w.putCode(0, 1)
      doAssert status(zlibWrap(w.finish(), []), 0) == isOk, "a lone end of block"
      doAssert status(zlibWrap(w.finish(), []), 1) == isTooShort
    doAssert dyn(litLens({97: 1}), [0]) == isBadCode or
      dyn(litLens({97: 1}), [0]) == isBadTable, "a lone literal"
    doAssert dyn(litLens({0: 1, 256: 2}), [0]) == isBadTable, "incomplete literal set 2"
    doAssert dyn(litLens({97: 1, 256: 1}), [1, 1, 1]) == isBadTable,
      "over-subscribed distance"
    doAssert dyn(litLens({97: 1, 256: 1}), [2, 2]) == isBadTable,
      "incomplete distance set"
    doAssert dyn(litLens({97: 1, 98: 1}), [0]) == isBadTable, "no end of block code"
    # code length code over-subscribed / incomplete
    for lens in [[1, 1, 1, 1], [0, 0, 0, 1]]:
      var w = BitWriter()
      w.put(1, 1)
      w.put(2, 2)
      w.put(0, 5)
      w.put(0, 5)
      w.put(0, 4)
      for l in lens:
        w.put(l, 3)
      w.put(0, 64)
      doAssert status(zlibWrap(w.finish(), []), 0) == isBadTable, $lens
    # HLIT 287 and HDIST 31
    for (hlit, hdist) in [(30, 0), (0, 30)]:
      var w = BitWriter()
      w.put(1, 1)
      w.put(2, 2)
      w.put(hlit, 5)
      w.put(hdist, 5)
      w.put(0, 4)
      w.put(0, 64)
      doAssert status(zlibWrap(w.finish(), []), 0) == isBadTable
    # a repeat (16) with nothing before it, and repeats past the table
    proc repeats(first: int, count: int): InflateStatus =
      # code length code: 16 -> 1 bit (1), 0 -> 1 bit (0)
      var w = BitWriter()
      w.put(1, 1)
      w.put(2, 2)
      w.put(0, 5)
      w.put(0, 5)
      w.put(0, 4)
      w.put(1, 3)
      w.put(0, 3)
      w.put(0, 3)
      w.put(1, 3)
      if first == 0:
        w.putCode(0, 1)
      for _ in 0 ..< count:
        w.putCode(1, 1)
        w.put(3, 2) # six
      w.put(0, 64)
      status(zlibWrap(w.finish(), []), 0)

    doAssert repeats(1, 1) == isBadTable, "repeat with nothing before it"
    doAssert repeats(0, 60) == isBadTable, "repeats past the table"
  block code_refusals:
    # symbol 286 in a fixed block: 8-bit code 11000110
    var w = BitWriter()
    w.put(1, 1)
    w.put(1, 2)
    w.putCode(0xC6, 8)
    w.put(0, 32)
    doAssert status(zlibWrap(w.finish(), []), 1) == isBadCode
    # symbol 257 then distance code 30
    w = BitWriter()
    w.put(1, 1)
    w.put(1, 2)
    w.putCode(0x30 + ord('a'), 8)
    w.putCode(1, 7) # 257: length 3
    w.putCode(30, 5)
    w.put(0, 32)
    doAssert status(zlibWrap(w.finish(), []), 4) == isBadCode
    # a match when the distance set has no code
    w = BitWriter()
    w.dynamicHeader(litLens({97: 2, 256: 2, 257: 2, 258: 2}, 259), [0])
    w.putCode(0, 2)
    w.putCode(2, 2)
    w.put(0, 64)
    doAssert status(zlibWrap(w.finish(), []), 4) == isBadCode
    # the same stream ending right after the length: invalid, not "ends too soon"
    w = BitWriter()
    w.dynamicHeader(litLens({97: 2, 256: 2, 257: 2, 258: 2}, 259), [0])
    w.putCode(0, 2)
    w.putCode(2, 2)
    var four = newSeq[byte](4)
    doAssert inflateRawInto(w.finish(), four).status == isBadCode
  block distance_before_start:
    var w = BitWriter()
    w.putFixed([Token(value: 3, dist: 1)], true)
    doAssert status(zlibWrap(w.finish(), []), 3) == isBadDistance
    w = BitWriter()
    w.putFixed([Token(value: 97), Token(value: 3, dist: 2)], true)
    doAssert status(zlibWrap(w.finish(), []), 4) == isBadDistance
    w = BitWriter()
    w.putFixed([Token(value: 97), Token(value: 3, dist: 1)], true)
    doAssert status(zlibWrap(w.finish(), bytesOf("aaaa")), 4) == isOk
  block truncation_at_every_byte:
    let data =
      bytesOf("the quick brown fox jumps over the lazy dog, the lazy dog, the lazy dog")
    for z in [zlibStored(data), zlibFixed(data), zlibDynamic(data)]:
      doAssert status(z, data.len) == isOk
      for cut in 0 ..< (z.len - 4):
        let st = status(z.toOpenArray(0, cut - 1), data.len)
        doAssert st == isTruncated, "cut at " & $cut & " of " & $z.len & ": " & $st
  block missing_checksum:
    doAssert describe(isBadHeader) == "the stream header is not valid"
    doAssert describe(isBadChecksum) == "the checksum or decoded size does not match"
    doAssert describe(isNoChecksum) == "the checksum trailer is missing or incomplete"
    for data in [newSeq[byte](), bytesOf("abcabcabcabc")]:
      for z in [zlibStored(data), zlibFixed(data), zlibDynamic(data)]:
        let blockEnd = z.len - 4
        for cut in blockEnd ..< z.len:
          for size in [data.len, data.len + 1]:
            var g = true
            let (r, b) = decode(z.toOpenArray(0, cut - 1), size, g)
            doAssert r.status == isNoChecksum,
              "cut checksum gave " & $r.status & " for buffer size " & $size
            doAssert g, "wrote past the buffer"
            doAssert r.used == blockEnd and r.written == data.len
            doAssert b[0 ..< r.written] == data
            doAssert sameResults(z.toOpenArray(0, cut - 1), size, 0, false) ==
              isNoChecksum
          if data.len > 0:
            doAssert status(z.toOpenArray(0, cut - 1), data.len - 1) == isTooLong
  block checksum_length_and_trailing:
    let data = patterned(5000)
    for z in [zlibStored(data), zlibFixed(data), zlibDynamic(data)]:
      var bad = z
      bad[^1] = bad[^1] xor 1
      doAssert status(bad, data.len) == isBadChecksum, "wrong Adler-32 must be refused"
      doAssert status(z, data.len - 1) == isTooLong
      doAssert status(z, data.len + 1) == isTooShort
      doAssert status(z & @[0'u8], data.len) == isTrailing
      doAssert status(z & @[0'u8], data.len + 1) == isTooShort
      var g = true
      let (r, b) = decode(z, data.len + 1, g)
      doAssert r.written == data.len and b[0 ..< data.len] == data
    block short_then_extra:
      let three = zlibStored(bytesOf("abc")) & @[0'u8]
      var g = true
      let (r, _) = decode(three, 10, g)
      doAssert r.status == isTooShort and r.written == 3, $r.status
    doAssert status(zlibStored([]), 0) == isOk
    doAssert status(zlibStored([]), 1) == isTooShort
  block many_empty_fixed_blocks:
    # 200,000 empty fixed blocks cost nothing: their tables are built once
    var w = BitWriter()
    for i in 0 ..< 200_001:
      w.putFixed([], i == 200_000)
    let z = zlibWrap(w.finish(), [])
    let t0 = cpuTime()
    doAssert status(z, 0) == isOk
    doAssert cpuTime() - t0 < 1.0, "empty fixed blocks are slow"
  block raw_stream:
    let data = patterned(3000)
    let raw = deflateDynamic(data) & @[1'u8, 2, 3]
    var out1 = newSeq[byte](data.len)
    let r = inflateRawInto(raw, out1)
    doAssert r.status == isOk and out1 == data and r.used == raw.len - 3
  block bomb:
    # 100 MB of zeros as a stream of about 1 MB, into a 1 KB buffer
    var toks = @[Token(value: 0)]
    for _ in 0 ..< 100_000_000 div 258 + 1:
      toks.add Token(value: 258, dist: 1)
    var w = BitWriter()
    w.putFixed(toks, true)
    let raw = w.finish()
    doAssert raw.len < 2_000_000
    var buf = newSeq[byte](1024 + Guard)
    for i in 1024 ..< buf.len:
      buf[i] = 0xA5
    let r = inflateRawInto(raw, buf.toOpenArray(0, 1023))
    doAssert r.status == isTooLong and r.written <= 1024, "the bomb: " & $r.status
    for i in 1024 ..< buf.len:
      doAssert buf[i] == 0xA5, "the bomb wrote past the buffer"
  block random_and_damaged_streams:
    var rng = Lcg(s: 77)
    var g = true
    let data = patterned(600) & randomBytes(200, 5)
    let seeds = [zlibStored(data), zlibFixed(data), zlibDynamic(data)]
    var seen: set[InflateStatus]
    for it in 0 ..< 6000:
      var z: seq[byte]
      if it mod 3 == 0:
        z = @[0x78'u8, 0x9C] & randomBytes(rng.next() mod 120, uint64(it), 256)
      else:
        z = seeds[it mod 3]
        for _ in 0 ..< 1 + rng.next() mod 3:
          z[rng.next() mod z.len] = byte(rng.next())
      let (r, _) = decode(z, data.len, g)
      seen.incl r.status
      doAssert g, "wrote past the buffer"
      doAssert r.written <= data.len and r.used <= z.len
    doAssert seen.card >= 4, $seen
  block differential_against_the_reference:
    let t0 = cpuTime()
    let kinds = differential(DiffInputs)
    doAssert kinds >= 6, "only " & $kinds & " statuses seen"
    when DiffInputs > 100_000:
      echo "differential: ", DiffInputs, " inputs, ", cpuTime() - t0, " s"
  checkDecoders()
  echo "tinflate: ok"

when isMainModule:
  main()
