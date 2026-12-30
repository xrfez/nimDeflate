## The public calls as a program sees them through `import nimDeflate`: every call
## gives for text (a `string`, a slice of one, an array or `seq` of `char`, `""`)
## what it gives for the same bytes, at run time and in a `const` (decoding and a
## `Deflater` in one from Nim 2.4); one loop over `feed` for both directions; `toString`;
## the checksums, whole and going on; and the list of names the import gives.
##
## Seen to fail: without the `textforms` exports, `gzip("hello")` did not compile.
## Passing no `level`, `sizeHint` or `final` on from a text form failed the
## assertion for its call. Without the length check in `toString` an empty result
## raised an index defect. A name added to or dropped from the exports failed "public names".
## Exposing Adler-32 helpers failed the public-surface assertions.
## Dropping the level from the text form of `addDeflateRaw` or `addGzip` failed "string".
## Passing no `final` on from the text form of the `feed` of a `Deflater` failed "Deflater,
## string". Leaving out that form, or the export of either form, failed to compile.
## Removing the export of `pieceReader.ok` failed to compile at `ok(default(FeedResult))`.
## Without the check for shared storage `addDeflate`, `addDeflateRaw` and `addGzip` each
## failed "whole, spare 0", and under `nim asan` read freed memory. Taking only a source
## that begins where the target does for a shared one failed for the slices, and
## not copying in a `const` "a slice of the target in a const". Without its test for
## empty input and target the check raised an index defect.
## Comparing the slice offset with the source length failed "addDeflate, 101 .. 199,
## spare 0". Treating separate buffers as shared failed "addGzip copied a separate source".
## Under `nim asan` a view on the bytes of an empty `string` stopped at "applying zero
## offset to null pointer". On Nim 2.2.0, with the constants inside `checkConst`, the file
## stopped at "cannot evaluate at compile time"; without the `when` around the decoding
## ones, at "cannot 'importc' variable at compile time; c_memcpy".
## Without the export of the byte form or of the text form of `crc32`, its call was a "type
## mismatch". Passing no `previous` on from a text form failed "crc32 going on, text" and
## "adler32 going on, text"; starting anew in a byte form whatever `previous` is failed
## "crc32 going on, bytes" and "adler32 going on, bytes". With `crc32` XORing its start with 1,
## `gzip` wrote a trailer that the `Deflater` did not, and the file failed "with `final`".
## The 610 and 6010 byte checksums are compared with the same calls at run time, so a fault
## in the code both use is not seen there.
## Without its `bind` each text form called the function of the same name in `owncalls`, and
## "own functions called" named it. The same with a name left out of the `bind` in
## `withBytes`. Without `useBothTargets` in deflate.nim it named `add`, `@` and
## "len of bytes".
## The table under "## The wrong decoder" in docs/limits.md is worked out from the
## decoders and compared as text. Changing the zlib row's raw cell from `isBadStored`
## to `isBadHeader` failed "zlib: page ["decodes", "`isBadHeader`", "`isBadHeader`"],
## worked out ["decodes", "`isBadStored`", "`isBadHeader`"]". Swapping that row's
## inflate and inflateRaw cells failed "zlib: page ["`isBadStored`", "decodes",
## "`isBadHeader`"], worked out ["decodes", "`isBadStored`", "`isBadHeader`"]".
## Taking out the zlib row failed "`found == 1` zlib".
## A `template` for the copy in `checkInflaterCopy`, so that both names are one `Inflater`,
## failed "Inflater copy".
## With `--mm:refc`, decoding the growing readers in a `const` did not compile: "attempt to
## access a nil address".

import std/[algorithm, assertions, os, random, sequtils, strutils]
import nimDeflate
import ./utils/owncalls

const
  Text = "hello, hello"
  Limit = 100

func bytes(s: string): seq[byte] =
  for c in s:
    result.add byte(c)

func chars(b: seq[byte]): string =
  for x in b:
    result.add char(x)

func toArray[N: static int, T](s: openArray[T]): array[N, T] =
  for i in 0 ..< N:
    result[i] = s[i]

template appended(call, src: untyped): untyped =
  ## What `call` appends to a `string` and to a `seq[byte]` that hold something.
  ## Level 0 stores the bytes, which no other level does with `Text`.
  block:
    var text = "x"
    var data = @[1'u8]
    call(text, src, 0)
    call(data, src, 0)
    (text, data)

template written(src: untyped): untyped =
  ## The six writers, each at a level that differs from the default in its bytes.
  (
    deflate(src),
    deflate(src, 0),
    deflateRaw(src),
    deflateRaw(src, 0),
    gzip(src),
    gzip(src, 0),
    appended(addDeflate, src),
    appended(addDeflateRaw, src),
    appended(addGzip, src),
  )

template filled(call, src: untyped): untyped =
  block:
    var dst: array[Text.len, byte]
    let r = call(src, dst)
    (r, dst)

template fed(format: DeflateFormat, src: untyped): untyped =
  ## One call without `final` and one with it, which alone ends zlib and gzip.
  block:
    var dst: array[Text.len, byte]
    var open = initInflater(format, Limit)
    var ended = initInflater(format, Limit)
    let first = open.feed(src, dst)
    let second = ended.feed(src, dst, final = true)
    (first, second, dst)

template sentAs(format: DeflateFormat, src: untyped): untyped =
  ## One call of a `Deflater` without `final`, then a flush, and one with it, at
  ## different levels.
  block:
    var head, all: array[64, byte]
    var open = initDeflater(format, 0)
    var ended = initDeflater(format)
    let first = open.feed(src, head)
    let second = ended.feed(src, all, final = true)
    var rest: array[64, byte]
    let flushed = open.flush(rest)
    (first, second, head, all, flushed, rest)

template sent(src: untyped): untyped =
  (sentAs(dfRaw, src), sentAs(dfZlib, src), sentAs(dfGzip, src))

template decoded(call, src: untyped): untyped =
  ## The result, one cut off by the limit, and the room a size hint reserves.
  (call(src, Limit), call(src, 3), call(src, Limit, sizeHint = 15).data.capacity)

template readNew(zlib, raw, gz: untyped): untyped =
  ## The three readers that return a new sequence.
  (decoded(inflate, zlib), decoded(inflateRaw, raw), decoded(gunzip, gz))

template readGiven(zlib, raw, gz: untyped): untyped =
  ## The readers that write into the caller's buffer.
  (
    filled(inflateInto, zlib),
    filled(inflateRawInto, raw),
    filled(gunzipInto, gz),
    fed(dfZlib, zlib),
    fed(dfRaw, raw),
    fed(dfGzip, gz),
  )

template read(zlib, raw, gz: untyped): untyped =
  ## The nine readers.
  (readNew(zlib, raw, gz), readGiven(zlib, raw, gz))

const
  Zlib = deflate(Text.bytes)
  Raw = deflateRaw(Text.bytes)
  Gz = gzip(Text.bytes)
  # Here and not in `checkConst`: Nim 2.2 cannot run these templates in a `const` inside a proc.
  Written = written(Text)
  Digits = "123456789"
  DigitSums =
    (crc32(Digits), adler32(Digits), crc32(Digits.bytes), adler32(Digits.bytes))
  DigitsOn = (crc32("6789", crc32("12345")), adler32("6789", adler32("12345")))
  # Longer than the blocks the checksum loops take (16 and 8 bytes), in a `const` too.
  LongText = "0123456789".repeat(61)
  HugeText = "0123456789".repeat(601)
  LongSums = (crc32(LongText), adler32(LongText))
  HugeSums = (crc32(HugeText), adler32(HugeText))

# Decoding or a `Deflater` in a `const` needs Nim 2.4: the compile-time interpreter of 2.2
# has no `copyMem`.
when (NimMajor, NimMinor) >= (2, 4):
  const
    ZlibText = Zlib.chars
    RawText = Raw.chars
    GzText = Gz.chars
    ReadGiven = readGiven(ZlibText, RawText, GzText)
    Sent = sent(Text)

# refc cannot return a new sequence from a `const` decode: the interpreter has no
# `capacity` of its sequences.
when (NimMajor, NimMinor) >= (2, 4) and not defined(gcRefc):
  const
    ReadNew = readNew(ZlibText, RawText, GzText)
    Decoded = gunzip(GzText, Limit).toString

proc checkWriters() =
  let data = Text.bytes
  let expected = written(data)
  let text = Text
  let padded = "<" & Text & ">"
  let charArray = toArray[Text.len, char](Text)
  let charSeq = @Text
  let byteArray = toArray[Text.len, byte](data)
  doAssert written(text) == expected, "string"
  doAssert written(padded.toOpenArray(1, Text.len)) == expected, "slice of a string"
  doAssert written(charArray) == expected, "array of char"
  doAssert written(charSeq) == expected, "seq of char"
  doAssert written(byteArray) == expected, "array of byte"
  let none = written(newSeq[byte]())
  let empty = newString(0)
  doAssert written("") == none, "empty string"
  doAssert written(empty) == none, "empty string made at run time"
  doAssert written(padded.toOpenArray(1, 0)) == none, "empty slice"
  doAssert written([]) == none, "[]"
  doAssert written(@[]) == none, "@[]"

proc checkReaders() =
  let expected = read(Zlib, Raw, Gz)
  let zlib = Zlib.chars
  let raw = Raw.chars
  let gz = Gz.chars
  doAssert read(zlib, raw, gz) == expected, "string"
  let zlibPadded = "<" & zlib & ">"
  let rawPadded = "<" & raw & ">"
  let gzPadded = "<" & gz & ">"
  doAssert read(
    zlibPadded.toOpenArray(1, zlib.len),
    rawPadded.toOpenArray(1, raw.len),
    gzPadded.toOpenArray(1, gz.len),
  ) == expected, "slice of a string"
  doAssert read(
    toArray[Zlib.len, char](zlib),
    toArray[Raw.len, char](raw),
    toArray[Gz.len, char](gz),
  ) == expected, "array of char"
  doAssert read(@zlib, @raw, @gz) == expected, "seq of char"
  doAssert read(
    toArray[Zlib.len, byte](Zlib),
    toArray[Raw.len, byte](Raw),
    toArray[Gz.len, byte](Gz),
  ) == expected, "array of byte"
  let nothing = newSeq[byte]()
  let none = read(nothing, nothing, nothing)
  let empty = newString(0)
  doAssert read("", "", "") == none, "empty string"
  doAssert read(empty, empty, empty) == none, "empty string made at run time"
  doAssert read([], [], []) == none, "[]"
  doAssert read(@[], @[], @[]) == none, "@[]"

proc checkDeflater() =
  let expected = sent(Text.bytes)
  for (r, whole) in [
    (expected[0], deflateRaw(Text)),
    (expected[1], deflate(Text)),
    (expected[2], gzip(Text)),
  ]:
    doAssert r[0].state == fsNeedInput and r[0].consumed == Text.len, "without `final`"
    doAssert r[1].ok and r[3][0 ..< r[1].written] == whole, "with `final`"
    doAssert r[4].state == fsNeedInput and r[5][r[4].written - 1] == 255, "`flush`"
  let text = Text
  let padded = "<" & Text & ">"
  doAssert sent(text) == expected, "Deflater, string"
  doAssert sent(padded.toOpenArray(1, Text.len)) == expected, "Deflater, slice"
  doAssert sent(toArray[Text.len, char](Text)) == expected, "Deflater, array of char"
  doAssert sent(@Text) == expected, "Deflater, seq of char"
  doAssert sent(toArray[Text.len, byte](Text.bytes)) == expected,
    "Deflater, array of byte"
  let none = sent(newSeq[byte]())
  doAssert sent("") == none, "Deflater, empty string"
  doAssert sent(newString(0)) == none, "Deflater, empty string made at run time"
  doAssert sent(padded.toOpenArray(1, 0)) == none, "Deflater, empty slice"
  doAssert sent([]) == none, "Deflater, []"
  doAssert sent(@[]) == none, "Deflater, @[]"

proc pump[S: Inflater | Deflater, T: byte | char](
    s: var S, src: openArray[T]
): seq[byte] =
  ## One loop for both directions, through a buffer of five bytes.
  result = @[]
  var dst: array[5, byte]
  var pos = 0
  var state = fsNeedInput
  while state != fsDone:
    # A slice of an empty source would compute an address from nil.
    let r =
      if pos < src.len:
        s.feed(src.toOpenArray(pos, src.high), dst, final = true)
      else:
        s.feed([], dst, final = true)
    result.add dst.toOpenArray(0, r.written - 1)
    pos += r.consumed
    state = r.state
    doAssert state != fsDone or r.ok, "the generic loop"

proc checkBothDirections() =
  for format in DeflateFormat:
    for data in [Text, ""]:
      var fromText, fromBytes = initDeflater(format)
      let packed = fromText.pump(data)
      doAssert fromBytes.pump(data.bytes) == packed, "pump of bytes, " & $format
      var bytesIn, textIn = initInflater(format, Limit)
      doAssert bytesIn.pump(packed) == data.bytes, "there and back, " & $format
      doAssert textIn.pump(packed.chars) == data.bytes, "back from text, " & $format

proc checkInflaterCopy() =
  ## A `var` copy of a running `Inflater` goes on from where the original was.
  let data = "0123456789".repeat(100).bytes
  let packed = deflate(data)
  var reader = initInflater(dfZlib, data.len)
  var head: array[100, byte]
  let first = reader.feed(packed, head)
  var copy = reader
  let rest = packed[first.consumed .. ^1]
  var tail, other = newSeq[byte](data.len)
  let a = reader.feed(rest, tail, final = true)
  let b = copy.feed(rest, other, final = true)
  doAssert a.ok and @head & tail[0 ..< a.written] == data
  doAssert b.ok and @head & other[0 ..< b.written] == data, "Inflater copy"

proc checkConst() =
  doAssert Written == written(Text.bytes), "writers in a const"
  when (NimMajor, NimMinor) >= (2, 4):
    let atRunTime = read(Zlib, Raw, Gz)
    doAssert ReadGiven[0] == atRunTime[1][0] and ReadGiven[1] == atRunTime[1][1] and
      ReadGiven[2] == atRunTime[1][2], "fixed buffer readers in a const"
    doAssert ReadGiven[3] == atRunTime[1][3] and ReadGiven[4] == atRunTime[1][4] and
      ReadGiven[5] == atRunTime[1][5], "feed in a const"
    doAssert Sent == sent(Text.bytes), "Deflater in a const"
  when (NimMajor, NimMinor) >= (2, 4) and not defined(gcRefc):
    # The room reserved at compile time is not the room the program has.
    let newAtRunTime = readNew(Zlib, Raw, Gz)
    doAssert ReadNew[0][0] == newAtRunTime[0][0] and ReadNew[1][0] == newAtRunTime[1][0] and
      ReadNew[2][0] == newAtRunTime[2][0], "growing readers in a const"
    doAssert Decoded == Text, "toString in a const"

proc checkStringOutput() =
  # What the doc comment of `inflateInto` says about a `string` as `dst`.
  let literal = "............"
  var text = literal
  doAssert inflateInto(Zlib, text.toOpenArrayByte(0, text.high)).ok
  doAssert text == Text and literal == "............", "string as dst"

proc withRoom[T: string | seq[byte]](data: T, spare: int): T =
  ## A copy of `data` with capacity for `spare` more bytes, and no more.
  result =
    when T is string:
      newStringOfCap(data.len + spare)
    else:
      newSeqOfCap[byte](data.len + spare)
  result.add data
  doAssert result.capacity == data.len + spare

template checkOwn(call, view, data: untyped) =
  ## `call` with a target that is also its source gives what a copy of the source gives.
  ## Without spare room the target moves at the first byte appended, with 8 bytes
  ## during the header or the blocks, with 40,000 never.
  for spare in [0, 8, 40_000]:
    for level in [0, 6]:
      var expected = data
      call(expected, data, level)
      var whole = data.withRoom(spare)
      call(whole, whole, level)
      doAssert whole == expected, astToStr(call) & ", whole, spare " & $spare
      for part in [
        data.len div 2 + 1 .. data.high,
        0 .. 0,
        4 .. data.high - 4,
        data.high .. data.high,
        7 .. 6,
      ]:
        let input = data[part]
        expected = data
        call(expected, input, level)
        var own = data.withRoom(spare)
        call(own, own.view(part.a, part.b), level)
        doAssert own == expected, astToStr(call) & ", " & $part & ", spare " & $spare

proc checkOneStorage() =
  ## `src` in the storage of `dst`: the text form on a `string`, the byte form on both.
  ## The long input makes two blocks at level 6. The tokens of the second fit where the
  ## target was before it moved, so a read of freed memory shows without a sanitizer.
  var random = initRand(1)
  for size in [200, 18_400]:
    let data = newSeqWith(size, byte(random.rand(255)))
    let text = data.chars
    checkOwn(addDeflate, toOpenArray, text)
    checkOwn(addDeflateRaw, toOpenArray, text)
    checkOwn(addGzip, toOpenArray, text)
    checkOwn(addDeflate, toOpenArrayByte, text)
    checkOwn(addDeflateRaw, toOpenArrayByte, text)
    checkOwn(addGzip, toOpenArrayByte, text)
    checkOwn(addDeflate, toOpenArray, data)
    checkOwn(addDeflateRaw, toOpenArray, data)
    checkOwn(addGzip, toOpenArray, data)
  var empty = newString(0)
  addGzip(empty, empty)
  doAssert empty == gzip("").chars, "an empty string as source and target"

func appendedToItself(): (string, seq[byte]) =
  result = (Text, Text.bytes)
  addGzip(result[0], result[0])
  addDeflate(result[1], result[1].toOpenArray(1, 3))

proc checkOneStorageInConst() =
  const Own = appendedToItself()
  doAssert Own[0] == Text & gzip(Text).chars, "a string as source and target in a const"
  doAssert Own[1] == Text.bytes & deflate("ell"), "a slice of the target in a const"

when declared(getMaxMem) and not defined(useMalloc):
  proc checkSeparateStorage() =
    const Size = 2 * 1024 * 1024
    let data = newString(Size)
    # Level 0 stores the input, and this capacity includes room for the gzip
    # header, stored-block headers and trailer.
    var target = newStringOfCap(Size + 1024)
    target.add 'x'
    let before = getMaxMem()
    addGzip(target, data, level = 0)
    doAssert getMaxMem() - before < Size, "addGzip copied a separate source"

proc checkProcValue() =
  ## A call kept in a variable needs its type spelled out, and is the byte form.
  let pack:
    proc(src: openArray[byte], level: range[0 .. 9]): seq[byte] {.nimcall, raises: [].} =
    gzip
  doAssert pack(Text.bytes, 6) == gzip(Text), "gzip as a value"

template sums(src: untyped): untyped =
  ## Both checksums from the start, and going on from those of "x".
  (crc32(src), adler32(src), crc32(src, crc32("x")), adler32(src, adler32("x")))

proc checkChecksums() =
  const Known = (0xCBF43926'u32, 0x091E01DE'u32)
  let text = Digits
  let padded = "<" & Digits & ">"
  let data = Digits.bytes
  doAssert (crc32(data), adler32(data)) == Known, "checksums of bytes"
  let expected = sums(data)
  doAssert expected[2] == crc32("x" & Digits), "crc32 going on, bytes"
  doAssert expected[3] == adler32("x" & Digits), "adler32 going on, bytes"
  doAssert (crc32(text), adler32(text)) == Known, "checksums of a string"
  doAssert crc32(text, crc32("x")) == expected[2], "crc32 going on, text"
  doAssert adler32(text, adler32("x")) == expected[3], "adler32 going on, text"
  doAssert sums(padded.toOpenArray(1, Digits.len)) == expected, "slice of a string"
  doAssert sums(toArray[Digits.len, char](Digits)) == expected, "array of char"
  doAssert sums(@Digits) == expected, "seq of char"
  doAssert sums(toArray[Digits.len, byte](data)) == expected, "array of byte"
  let none = (0'u32, 1'u32, crc32("x"), adler32("x"))
  doAssert sums("") == none, "checksums of an empty string"
  doAssert sums(newString(0)) == none, "an empty string made at run time"
  doAssert sums(newSeq[byte]()) == none, "checksums of no bytes"
  doAssert sums(padded.toOpenArray(1, 0)) == none, "checksums of an empty slice"
  doAssert sums([]) == none, "checksums of []"
  doAssert sums(@[]) == none, "checksums of @[]"
  doAssert DigitSums == (Known[0], Known[1], Known[0], Known[1]), "checksums in a const"
  doAssert DigitsOn == Known, "going on in a const"
  let long = LongText
  doAssert (crc32(long), adler32(long)) == LongSums,
    "checksums of 610 bytes, against a const"
  let huge = HugeText
  doAssert (crc32(huge), adler32(huge)) == HugeSums,
    "checksums of 6010 bytes, against a const"
  # The empty IEND chunk, whose checksum every PNG file ends with.
  doAssert crc32("", crc32("IEND")) == 0xAE426082'u32, "a PNG chunk without data"

proc checkChecksumCuts() =
  ## The checksum of the whole from two pieces, either of which can be empty, and from
  ## pieces of every size. 600 bytes reach each loop of both checksums.
  var random = initRand(2)
  let data = newSeqWith(600, byte(random.rand(255)))
  let text = data.chars
  let expected = (crc32(data), adler32(data))
  for cut in 0 .. data.len:
    let head = data[0 ..< cut]
    let tail = data[cut .. ^1]
    doAssert (crc32(tail, crc32(head)), adler32(tail, adler32(head))) == expected,
      "bytes cut at " & $cut
    doAssert (
      crc32(tail.chars, crc32(head.chars)), adler32(tail.chars, adler32(head.chars))
    ) == expected, "text cut at " & $cut
  for size in 1 .. data.len:
    var crc = 0'u32
    var adler = 1'u32
    for first in countup(0, data.high, size):
      let last = min(first + size, data.len) - 1
      crc = crc32(text.toOpenArray(first, last), crc)
      adler = adler32(data.toOpenArray(first, last), adler)
    doAssert (crc, adler) == expected, "pieces of " & $size

proc checkOwnFunctions() =
  ## A program may have a `crc32` for bytes, or any other of these names, of its own. This
  ## module calls the forms as `owncalls` compiled them, so the other checks hold for them.
  let called = ownCalls()
  doAssert called.len == 0, "own functions called: " & $called.deduplicate

proc checkToString() =
  let packed = gzip(Text)
  doAssert gunzip(packed, Limit).toString == Text, "good stream"
  let cut = gunzip(packed.toOpenArray(0, packed.high - 1), Limit)
  doAssert cut.status == isNoChecksum and cut.toString == Text, "cut stream"
  let partial = gunzip(packed, limit = 3)
  doAssert partial.toString == "hel", "partial output"
  doAssert gunzip(gzip(""), Limit).toString == "", "empty stream"
  doAssert gunzip("", Limit).toString == "", "no stream"

proc checkNames() =
  ## Every public name comes from an `export` statement of the main module, so its
  ## source says what the import gives.
  const Source = staticRead("../src/nimDeflate.nim")
  var names: seq[string]
  var listing = false
  for line in Source.splitLines:
    let code = line.split('#')[0]
    doAssert '*' notin code, "a declaration of its own: " & line
    listing = code.startsWith("export ") or (listing and code.startsWith(" "))
    if listing:
      for part in code.replace("export ", "").split(','):
        if part.strip.len > 0:
          let halves = part.strip.split('.')
          doAssert halves.len == 2, "not one name of one module: " & part
          names.add halves[1]
  names.sort
  const Public = [
    "DeflateFormat", "Deflater", "FeedResult", "FeedState", "InflateResult",
    "InflateStatus", "Inflated", "Inflater", "addDeflate", "addDeflateRaw", "addGzip",
    "adler32", "crc32", "deflate", "deflateRaw", "describe", "feed", "flush", "gunzip",
    "gunzipInto", "gzip", "inflate", "inflateInto", "inflateRaw", "inflateRawInto",
    "initDeflater", "initInflater", "ok", "status", "toString",
  ]
  doAssert names.deduplicate(isSorted = true) == @Public, "public names: " & $names
  static:
    doAssert declared(DeflateFormat) and declared(FeedResult) and declared(FeedState)
    doAssert declared(InflateResult) and declared(InflateStatus) and declared(Inflated)
    doAssert declared(Inflater) and declared(describe) and declared(initInflater)
    doAssert declared(Deflater) and declared(initDeflater)
    doAssert compiles((var s: Deflater; var dst: array[1, byte]; s.flush(dst)))
    doAssert declared(ok) and declared(status) and declared(toString)
    doAssert not declared(crc32Update) and not declared(adler32Update)
  # Two modules export an `ok`, so the name alone does not show that both are there.
  doAssert not ok(default(FeedResult)) and not ok(InflateResult(status: isTruncated))
  doAssert not ok(Inflated(status: isTruncated))

proc checkWrongDecoder() =
  ## The table under "## The wrong decoder", worked out from the decoders.
  ## A cell is "decodes" when the status is `isOk`, otherwise the status in backticks.
  const Head =
    "| The input is | `inflate`, `inflateInto` | `inflateRaw`, `inflateRawInto` | " &
    "`gunzip`, `gunzipInto` |"
  let page = readFile(currentSourcePath().parentDir.parentDir / "docs" / "limits.md")
  var lines: seq[string] = @[]
  var after = false
  for line in page.splitLines:
    if after:
      lines.add line
    elif line == "## The wrong decoder":
      after = true
  var head = ""
  for line in lines:
    if head.len == 0 and line.startsWith("|"):
      head = line
  doAssert head == Head, head
  let packed = [deflateRaw(Text), deflate(Text), gzip(Text)]
  for i, name in ["raw", "zlib", "gzip"]:
    var worked: array[3, string]
    # The head row names inflate, then inflateRaw, then gunzip.
    for j, format in [dfZlib, dfRaw, dfGzip]:
      var dst: array[Text.len, byte]
      let (whole, into) =
        case format
        of dfRaw:
          (inflateRaw(packed[i], Limit).status, inflateRawInto(packed[i], dst).status)
        of dfZlib:
          (inflate(packed[i], Limit).status, inflateInto(packed[i], dst).status)
        of dfGzip:
          (gunzip(packed[i], Limit).status, gunzipInto(packed[i], dst).status)
      var s = initInflater(format, Limit)
      var pos = 0
      var fed = default(FeedResult)
      while fed.state != fsDone:
        let last = min(pos, packed[i].high)
        fed =
          s.feed(packed[i].toOpenArray(pos, last), dst, final = last == packed[i].high)
        pos += fed.consumed
      doAssert whole == into and into == fed.status, name & " " & $format
      worked[j] =
        if whole == isOk:
          "decodes"
        else:
          "`" & $whole & "`"
    var found = 0
    var got: array[3, string]
    for line in lines:
      if line.startsWith("| " & name):
        inc found
        let cells = line.split('|').mapIt(it.strip).filterIt(it.len > 0)
        if cells.len >= 3:
          got = [cells[^3], cells[^2], cells[^1]]
    doAssert found == 1, name
    doAssert got == worked, name & ": page " & $got & ", worked out " & $worked

# First: with a call of a program's own in a text form the other checks fail too.
checkOwnFunctions()
when declared(checkSeparateStorage):
  checkSeparateStorage()
checkWriters()
checkReaders()
checkDeflater()
checkBothDirections()
checkInflaterCopy()
checkConst()
checkStringOutput()
checkOneStorage()
checkOneStorageInConst()
checkProcValue()
checkChecksums()
checkChecksumCuts()
checkToString()
checkNames()
checkWrongDecoder()
