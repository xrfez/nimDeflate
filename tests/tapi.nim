## The public calls as a program sees them through `import nimDeflate`: every call
## gives for text (a `string`, a slice of one, an array or `seq` of `char`, `""`)
## what it gives for the same bytes, at run time and in a `const`; `toString`;
## and the list of names the import gives.
##
## Seen to fail: without the `textforms` exports, `gzip("hello")` did not compile.
## Passing no `level`, `sizeHint` or `final` on from a text form failed the
## assertion for its call. Without the length check in `toString` an empty result
## raised an index defect. A name added to or dropped from the exports failed "public names".

import std/[algorithm, assertions, sequtils, strutils]
import nimDeflate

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
  block:
    var text = "x"
    var data = @[1'u8]
    call(text, src, 1)
    call(data, src, 1)
    (text, data)

template written(src: untyped): untyped =
  ## The six writers. Level 1 differs from the default in the zlib header.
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

template decoded(call, src: untyped): untyped =
  ## The result, one cut off by the limit, and the room a size hint reserves.
  (call(src, Limit), call(src, 3), call(src, Limit, sizeHint = 15).data.capacity)

template read(zlib, raw, gz: untyped): untyped =
  ## The seven readers.
  (
    decoded(inflate, zlib),
    decoded(inflateRaw, raw),
    decoded(gunzip, gz),
    filled(inflateInto, zlib),
    filled(inflateRawInto, raw),
    filled(gunzipInto, gz),
    fed(dfZlib, zlib),
    fed(dfRaw, raw),
    fed(dfGzip, gz),
  )

const
  Zlib = deflate(Text.bytes)
  Raw = deflateRaw(Text.bytes)
  Gz = gzip(Text.bytes)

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
  doAssert written("") == none, "empty string"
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
  doAssert read("", "", "") == none, "empty string"
  doAssert read([], [], []) == none, "[]"
  doAssert read(@[], @[], @[]) == none, "@[]"

proc checkConst() =
  const
    ZlibText = Zlib.chars
    RawText = Raw.chars
    GzText = Gz.chars
    Written = written(Text)
    Read = read(ZlibText, RawText, GzText)
    Decoded = gunzip(GzText, Limit).toString
  doAssert Written == written(Text.bytes), "writers in a const"
  # The room reserved at compile time is not the room the program has.
  let atRunTime = read(Zlib, Raw, Gz)
  doAssert Read[0][0] == atRunTime[0][0] and Read[1][0] == atRunTime[1][0] and
    Read[2][0] == atRunTime[2][0], "growing readers in a const"
  doAssert Read[3] == atRunTime[3] and Read[4] == atRunTime[4] and
    Read[5] == atRunTime[5], "fixed buffer readers in a const"
  doAssert Read[6] == atRunTime[6] and Read[7] == atRunTime[7] and
    Read[8] == atRunTime[8], "feed in a const"
  doAssert Decoded == Text, "toString in a const"

proc checkStringOutput() =
  # What the doc comment of `inflateInto` says about a `string` as `dst`.
  let literal = "............"
  var text = literal
  doAssert inflateInto(Zlib, text.toOpenArrayByte(0, text.high)).ok
  doAssert text == Text and literal == "............", "string as dst"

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
    "DeflateFormat", "FeedResult", "FeedState", "InflateResult", "InflateStatus",
    "Inflated", "Inflater", "addDeflate", "addDeflateRaw", "addGzip", "deflate",
    "deflateRaw", "describe", "feed", "gunzip", "gunzipInto", "gzip", "inflate",
    "inflateInto", "inflateRaw", "inflateRawInto", "initInflater", "ok", "status",
    "toString",
  ]
  doAssert names.deduplicate(isSorted = true) == @Public, "public names: " & $names
  static:
    doAssert declared(DeflateFormat) and declared(FeedResult) and declared(FeedState)
    doAssert declared(InflateResult) and declared(InflateStatus) and declared(Inflated)
    doAssert declared(Inflater) and declared(describe) and declared(initInflater)
    doAssert declared(ok) and declared(status) and declared(toString)

checkWriters()
checkReaders()
checkConst()
checkStringOutput()
checkToString()
checkNames()
