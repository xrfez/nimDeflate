## A program whose own functions have the names and parameters of the library's, and those
## of what the library calls inside its text forms. Used by `tapi`.
##
## Nim compiles a generic call once for each type, with the names known where it is first
## used. So this must be the first module of a test to call the library with text.

import nimDeflate

var called: seq[string]

proc note(name: string) {.noSideEffect, raises: [].} =
  # A text form cannot call what has side effects. Such a function of a program's own would
  # stop the compiler instead of being noticed here.
  when nimvm:
    discard
  else:
    {.cast(noSideEffect).}:
      system.add(called, name)

{.push used.}

proc deflate(src: openArray[byte], level: range[0 .. 9] = 6): seq[byte] =
  note "deflate"

proc deflateRaw(src: openArray[byte], level: range[0 .. 9] = 6): seq[byte] =
  note "deflateRaw"

proc gzip(src: openArray[byte], level: range[0 .. 9] = 6): seq[byte] =
  note "gzip"

proc addDeflate(
    dst: var (string | seq[byte]), src: openArray[byte], level: range[0 .. 9] = 6
) =
  note "addDeflate"

proc addDeflateRaw(
    dst: var (string | seq[byte]), src: openArray[byte], level: range[0 .. 9] = 6
) =
  note "addDeflateRaw"

proc addGzip(
    dst: var (string | seq[byte]), src: openArray[byte], level: range[0 .. 9] = 6
) =
  note "addGzip"

proc inflate(src: openArray[byte], limit: int, sizeHint = 0): Inflated =
  note "inflate"

proc inflateRaw(src: openArray[byte], limit: int, sizeHint = 0): Inflated =
  note "inflateRaw"

proc gunzip(src: openArray[byte], limit: int, sizeHint = 0): Inflated =
  note "gunzip"

proc inflateInto(src: openArray[byte], dst: var openArray[byte]): InflateResult =
  note "inflateInto"

proc inflateRawInto(src: openArray[byte], dst: var openArray[byte]): InflateResult =
  note "inflateRawInto"

proc gunzipInto(src: openArray[byte], dst: var openArray[byte]): InflateResult =
  note "gunzipInto"

proc feed(
    s: var Inflater, src: openArray[byte], dst: var openArray[byte], final = false
): FeedResult =
  note "feed of an Inflater"

proc feed(
    s: var Deflater, src: openArray[byte], dst: var openArray[byte], final = false
): FeedResult =
  note "feed of a Deflater"

func crc32(data: openArray[byte], previous = 0'u32): uint32 =
  note "crc32"

func adler32(data: openArray[byte], previous = 1'u32): uint32 =
  note "adler32"

func len(text: openArray[char]): int =
  note "len of text"
  system.len(text)

func len(data: openArray[byte]): int =
  note "len of bytes"
  system.len(data)

func high(text: openArray[char]): int =
  note "high"
  system.high(text)

template toOpenArrayByte(text: openArray[char], first, last: int): untyped =
  note "toOpenArrayByte"
  system.toOpenArrayByte(text, first, last)

proc add(dst: var string, value: char) =
  note "add"
  system.add(dst, value)

func `@`(data: openArray[byte]): seq[byte] =
  note "@"
  system.`@`(data)

{.pop.}

proc ownCalls*(): seq[string] =
  ## Calls every text form, and the byte forms that take a `string` or a `seq` to append
  ## to. Returns the names of this module's functions that were called.
  const Bytes = [1'u8, 2, 3]
  let text = "123456789"
  var dst: array[64, byte]
  called.setLen 0
  discard nimDeflate.deflate(text)
  discard nimDeflate.deflateRaw(text)
  discard nimDeflate.gzip(text)
  discard nimDeflate.inflate(text, limit = 10)
  discard nimDeflate.inflateRaw(text, limit = 10)
  discard nimDeflate.gunzip(text, limit = 10)
  discard nimDeflate.inflateInto(text, dst)
  discard nimDeflate.inflateRawInto(text, dst)
  discard nimDeflate.gunzipInto(text, dst)
  var reader = initInflater(dfRaw, 10)
  discard nimDeflate.feed(reader, text, dst, final = true)
  var writer = initDeflater(dfRaw)
  discard nimDeflate.feed(writer, text, dst, final = true)
  discard nimDeflate.crc32(text)
  discard nimDeflate.crc32("")
  discard nimDeflate.adler32(text)
  var asText = ""
  var asBytes: seq[byte]
  template append(call: untyped) =
    call(asText, text)
    call(asBytes, text)
    call(asText, Bytes)
    call(asBytes, Bytes)
    call(asText, asText)
    call(asBytes, asBytes)

  append(nimDeflate.addDeflate)
  append(nimDeflate.addDeflateRaw)
  append(nimDeflate.addGzip)
  result = called
