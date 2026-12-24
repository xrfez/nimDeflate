## The calls of the library for input held as text: a `string`, or an array, `seq`
## or slice of `char`. Each reads the text's bytes in place.

# `[C: char]` and no `[B: byte | char]`, plain overload or `string` parameter: the
# first two make `deflate(@[])` and `feed([], ...)` fail to compile, the last
# refuses slices and arrays of `char`.

import ./deflate, ./inflate, ./gunzip, ./pieces

template withBytes(src, call: untyped): untyped =
  ## `call`, in which `bytes` stands for the bytes of `src`. An empty `string` has no
  ## storage, and a view on it would compute an address from nil.
  if src.len > 0:
    template bytes(): untyped {.inject.} =
      src.toOpenArrayByte(0, src.high)

    call
  else:
    template bytes(): untyped {.inject.} =
      default(array[0, byte])

    call

proc deflate*[C: char](
    src: openArray[C], level: range[0 .. 9] = 6
): seq[byte] {.inline, raises: [].} =
  ## The same for text.
  src.withBytes:
    deflate(bytes, level)

proc deflateRaw*[C: char](
    src: openArray[C], level: range[0 .. 9] = 6
): seq[byte] {.inline, raises: [].} =
  ## The same for text.
  src.withBytes:
    deflateRaw(bytes, level)

proc gzip*[C: char](
    src: openArray[C], level: range[0 .. 9] = 6
): seq[byte] {.inline, raises: [].} =
  ## The same for text.
  src.withBytes:
    gzip(bytes, level)

proc addDeflate*[C: char](
    dst: var (string | seq[byte]), src: openArray[C], level: range[0 .. 9] = 6
) {.inline, raises: [].} =
  ## The same for text.
  src.withBytes:
    addDeflate(dst, bytes, level)

proc addDeflateRaw*[C: char](
    dst: var (string | seq[byte]), src: openArray[C], level: range[0 .. 9] = 6
) {.inline, raises: [].} =
  ## The same for text.
  src.withBytes:
    addDeflateRaw(dst, bytes, level)

proc addGzip*[C: char](
    dst: var (string | seq[byte]), src: openArray[C], level: range[0 .. 9] = 6
) {.inline, raises: [].} =
  ## The same for text.
  src.withBytes:
    addGzip(dst, bytes, level)

proc inflate*[C: char](
    src: openArray[C], limit: int, sizeHint = 0
): Inflated {.inline, raises: [].} =
  ## The same for text.
  src.withBytes:
    inflate(bytes, limit, sizeHint)

proc inflateRaw*[C: char](
    src: openArray[C], limit: int, sizeHint = 0
): Inflated {.inline, raises: [].} =
  ## The same for text.
  src.withBytes:
    inflateRaw(bytes, limit, sizeHint)

proc gunzip*[C: char](
    src: openArray[C], limit: int, sizeHint = 0
): Inflated {.inline, raises: [].} =
  ## The same for text.
  src.withBytes:
    gunzip(bytes, limit, sizeHint)

proc inflateInto*[C: char](
    src: openArray[C], dst: var openArray[byte]
): InflateResult {.inline, raises: [].} =
  ## The same for text. To decode into a `string`, size it first and pass
  ## `text.toOpenArrayByte(0, text.high)` as `dst`. It must not overlap `src`.
  src.withBytes:
    inflateInto(bytes, dst)

proc inflateRawInto*[C: char](
    src: openArray[C], dst: var openArray[byte]
): InflateResult {.inline, raises: [].} =
  ## The same for text. A `string` serves as `dst` as with `inflateInto`, and must
  ## not overlap `src`.
  src.withBytes:
    inflateRawInto(bytes, dst)

proc gunzipInto*[C: char](
    src: openArray[C], dst: var openArray[byte]
): InflateResult {.inline, raises: [].} =
  ## The same for text. A `string` serves as `dst` as with `inflateInto`, and must
  ## not overlap `src`.
  src.withBytes:
    gunzipInto(bytes, dst)

proc feed*[C: char](
    s: var Inflater, src: openArray[C], dst: var openArray[byte], final = false
): FeedResult {.inline, raises: [].} =
  ## The same for text. A `string` serves as `dst` as with `inflateInto`, and must
  ## not overlap `src`.
  src.withBytes:
    s.feed(bytes, dst, final)

func toString*(r: Inflated): string {.raises: [].} =
  ## Returns a copy of `data` as text, whatever the status. Check `ok` to know
  ## whether the bytes are complete and verified.
  result = newString(r.data.len)
  if r.data.len > 0:
    copyMem(addr result[0], addr r.data[0], r.data.len)
