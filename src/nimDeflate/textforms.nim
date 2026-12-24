## The calls of the library for input held as text: a `string`, or an array, `seq`
## or slice of `char`. Each reads the text's bytes in place.

# `[C: char]` and no `[B: byte | char]`, plain overload or `string` parameter: the
# first two make `deflate(@[])` and `feed([], ...)` fail to compile, the last
# refuses slices and arrays of `char`.

import ./deflate, ./inflate, ./gunzip, ./pieces

proc deflate*[C: char](
    src: openArray[C], level: range[0 .. 9] = 6
): seq[byte] {.inline, raises: [].} =
  ## The same for text.
  deflate(src.toOpenArrayByte(0, src.high), level)

proc deflateRaw*[C: char](
    src: openArray[C], level: range[0 .. 9] = 6
): seq[byte] {.inline, raises: [].} =
  ## The same for text.
  deflateRaw(src.toOpenArrayByte(0, src.high), level)

proc gzip*[C: char](
    src: openArray[C], level: range[0 .. 9] = 6
): seq[byte] {.inline, raises: [].} =
  ## The same for text.
  gzip(src.toOpenArrayByte(0, src.high), level)

proc addDeflate*[C: char](
    dst: var (string | seq[byte]), src: openArray[C], level: range[0 .. 9] = 6
) {.inline, raises: [].} =
  ## The same for text.
  addDeflate(dst, src.toOpenArrayByte(0, src.high), level)

proc addDeflateRaw*[C: char](
    dst: var (string | seq[byte]), src: openArray[C], level: range[0 .. 9] = 6
) {.inline, raises: [].} =
  ## The same for text.
  addDeflateRaw(dst, src.toOpenArrayByte(0, src.high), level)

proc addGzip*[C: char](
    dst: var (string | seq[byte]), src: openArray[C], level: range[0 .. 9] = 6
) {.inline, raises: [].} =
  ## The same for text.
  addGzip(dst, src.toOpenArrayByte(0, src.high), level)

proc inflate*[C: char](
    src: openArray[C], limit: int, sizeHint = 0
): Inflated {.inline, raises: [].} =
  ## The same for text.
  inflate(src.toOpenArrayByte(0, src.high), limit, sizeHint)

proc inflateRaw*[C: char](
    src: openArray[C], limit: int, sizeHint = 0
): Inflated {.inline, raises: [].} =
  ## The same for text.
  inflateRaw(src.toOpenArrayByte(0, src.high), limit, sizeHint)

proc gunzip*[C: char](
    src: openArray[C], limit: int, sizeHint = 0
): Inflated {.inline, raises: [].} =
  ## The same for text.
  gunzip(src.toOpenArrayByte(0, src.high), limit, sizeHint)

proc inflateInto*[C: char](
    src: openArray[C], dst: var openArray[byte]
): InflateResult {.inline, raises: [].} =
  ## The same for text. To decode into a `string`, size it first and pass
  ## `text.toOpenArrayByte(0, text.high)` as `dst`. It must not overlap `src`.
  inflateInto(src.toOpenArrayByte(0, src.high), dst)

proc inflateRawInto*[C: char](
    src: openArray[C], dst: var openArray[byte]
): InflateResult {.inline, raises: [].} =
  ## The same for text. A `string` serves as `dst` as with `inflateInto`, and must
  ## not overlap `src`.
  inflateRawInto(src.toOpenArrayByte(0, src.high), dst)

proc gunzipInto*[C: char](
    src: openArray[C], dst: var openArray[byte]
): InflateResult {.inline, raises: [].} =
  ## The same for text. A `string` serves as `dst` as with `inflateInto`, and must
  ## not overlap `src`.
  gunzipInto(src.toOpenArrayByte(0, src.high), dst)

proc feed*[C: char](
    s: var Inflater, src: openArray[C], dst: var openArray[byte], final = false
): FeedResult {.inline, raises: [].} =
  ## The same for text. A `string` serves as `dst` as with `inflateInto`, and must
  ## not overlap `src`.
  s.feed(src.toOpenArrayByte(0, src.high), dst, final)

func toString*(r: Inflated): string {.raises: [].} =
  ## Returns a copy of `data` as text, whatever the status. Check `ok` to know
  ## whether the bytes are complete and verified.
  result = newString(r.data.len)
  if r.data.len > 0:
    copyMem(addr result[0], addr r.data[0], r.data.len)
