# nimDeflate: the API

Everything `import nimDeflate` gives you. Run `nim apidoc` with Nim 2.4 or newer to regenerate this page from the doc comments in `src/`.
The public API is what `import nimDeflate` exposes, and the modules under `nimDeflate/...` can change or move in any release.
For guides and examples, start at [index.md](index.md).

## nimDeflate/adler32

### `adler32`

```nim fragment
func adler32(data: openArray[byte]; previous = 1'u32): uint32
```

Returns the Adler-32 that ends a zlib stream (RFC 1950), 1 for empty input. To go on
after earlier bytes, pass their checksum as `previous`: `adler32(b, adler32(a))` is
the checksum of `a` followed by `b`. `deflate` writes it and `inflate` checks it.

Raises nothing.

## nimDeflate/crc32

### `crc32`

```nim fragment
func crc32(data: openArray[byte]; previous = 0'u32): uint32
```

Returns the CRC-32 that gzip, zip and PNG store, 0 for empty input. To go on after
earlier bytes, pass their checksum as `previous`: `crc32(b, crc32(a))` is the
checksum of `a` followed by `b`. In PNG it covers the type and the data of a chunk,
not the length: `crc32(data, crc32("IDAT"))`.

Raises nothing.

## nimDeflate/deflate

### `addDeflateRaw`

```nim fragment
proc addDeflateRaw(dst: var (string | seq[byte]); src: openArray[byte];
                   level: range[0 .. 9] = 6)
```

Appends a raw Deflate stream (RFC 1951) for `src` to `dst` and pads it to
a byte boundary. Uses the same levels as `deflate`. `src` may be `dst` or a
slice of it. Its bytes as they were at the call are then copied first.

Raises nothing.

### `addDeflate`

```nim fragment
proc addDeflate(dst: var (string | seq[byte]); src: openArray[byte];
                level: range[0 .. 9] = 6)
```

Appends a zlib stream for `src` to `dst`, with the same levels as `deflate`.
`src` may be `dst` or a slice of it, as with `addDeflateRaw`.

Raises nothing.

### `addGzip`

```nim fragment
proc addGzip(dst: var (string | seq[byte]); src: openArray[byte];
             level: range[0 .. 9] = 6)
```

Appends one gzip member (RFC 1952) to `dst`, using the levels of `deflate`.
`src` may be `dst` or a slice of it, as with `addDeflateRaw`.

Raises nothing.

### `deflate`

```nim fragment
proc deflate(src: openArray[byte]; level: range[0 .. 9] = 6): seq[byte]
```

Encodes `src` as a deterministic zlib stream (RFC 1950 and 1951).
Level 0 stores bytes verbatim. Levels 1 through 9 search progressively
more of the 32 KiB history for matches. More search usually, not always,
gives smaller output. Beyond the six zlib wrapper bytes, worst-case
growth is five bytes per 16,383 input bytes (65,535 at level 0),
rounding up to at least one block. A `level` that is not 0 to 9 stops the program
with a `RangeDefect` in every build, before anything is written.

Raises nothing.

### `deflateRaw`

```nim fragment
proc deflateRaw(src: openArray[byte]; level: range[0 .. 9] = 6): seq[byte]
```

Encodes `src` as a raw Deflate stream (RFC 1951) ending at a byte boundary.
Uses the same levels as `deflate`.

Raises nothing.

### `gzip`

```nim fragment
proc gzip(src: openArray[byte]; level: range[0 .. 9] = 6): seq[byte]
```

Encodes `src` as one deterministic gzip member with no filename or timestamp.
Uses the same levels as `deflate`.

Raises nothing.

## nimDeflate/deflater

### `Deflater`

```nim fragment
Deflater = object
```

Compresses one stream a buffer at a time, for input or output that does not fit in
memory. The value is under 3 KB; from the first `feed` or `flush` it also holds
about 560 KB on the heap (200 KB at level 0). Assignment copies all of it, but with
`--mm:refc` a `let` from a variable shares the sequences: use a `var`. A default
value does what `initDeflater(dfRaw)` does.

### `initDeflater`

```nim fragment
proc initDeflater(format: DeflateFormat; level: range[0 .. 9] = 6): Deflater
```

Starts a stream in `format`, with the levels of `deflate`. Allocates nothing; the
first `feed` or `flush` does. For another stream assign a new value. A `level` that is
not 0 to 9 stops the program as in `deflate`.

Raises nothing.

### `feed`

```nim fragment
proc feed(s: var Deflater; src: openArray[byte]; dst: var openArray[byte];
          final = false): FeedResult
```

Takes input from `src` and writes compressed bytes to the start of `dst`, as far as
both allow. `src` and `dst` must not overlap. Advance by `consumed` and take
`written` bytes on every return. On `fsNeedInput` all of `src` was taken: offer
more, or say `final` with the last input or with none. On `fsNeedOutput` offer
fresh room and the unconsumed suffix. On `fsDone` the stream is complete with its
checksum, `ok` is true, `used` counts the input in it and `total` the bytes written.

Once `final` came and all of that call's input was taken the stream is ending:
later input is not taken. After `fsDone` every call gives `fsDone` and takes and
writes nothing. The header comes at once, then a block at a time, the first after
17 KB to 4.3 MB of input; `flush` gets it out sooner. Without a `flush` the bytes
are those of `deflateRaw`, `deflate` or `gzip` for the same input and level, however
it is cut. No input makes it fail.

While a `flush` still needs room, `feed` first writes the rest of that flush and
takes input only then.

Raises nothing.

### `flush`

```nim fragment
proc flush(s: var Deflater; dst: var openArray[byte]): FeedResult
```

Writes all input taken so far in a form the reader can decode at once. Meant for a
connection whose other side waits for it: `feed` alone may hold megabytes back.
Ends the open block and adds an empty stored one, so that the output ends in
`00 00 FF FF`, like zlib's `Z_SYNC_FLUSH`. Later matches still reach back over it.

Take `written` bytes from the start of `dst` on every return. On `fsNeedOutput` call
again with fresh room, which goes on with the same flush. On `fsNeedInput` it is
through. With no input since the last flush, or since the start, it writes nothing
but a header that is not out yet. Once the stream is ending it adds no flush and
does what `feed` does then: it writes the rest, up to `fsDone`.

Each flush makes the stream larger. On 1.3 MB of source text at level 6 it was 0.4%
with one every 16 KB, 3% every 4 KB, 12% every 1 KB and 44% every 100 bytes. The
bytes then differ from those of the whole-buffer calls, and depend only on the
input, the level, the format and the places of the flushes.

Raises nothing.

## nimDeflate/gunzip

### `gunzipInto`

```nim fragment
proc gunzipInto(src: openArray[byte]; dst: var openArray[byte]): InflateResult
```

Decodes all gzip members in `src` into `dst`, a buffer of the exact total
size, without heap allocation. Checks header CRCs and skips header fields.
`written` includes earlier members and any bytes decoded before failure.
A valid short result gives `isTooShort` even if extra bytes follow it.
Zero padding at the end counts toward `used`. Other trailing bytes do not.
`src` and `dst` must not overlap.

Raises nothing.

### `gunzip`

```nim fragment
proc gunzip(src: openArray[byte]; limit: int; sizeHint = 0): Inflated
```

Decodes all gzip members in `src` up to a total of `limit` bytes. Negative
limits count as zero. A positive `sizeHint` reserves at most the limit and
`src.len * 1032` bytes. Checks header CRCs and skips header fields.
On failure `data` keeps the decoded prefix. `used` stops before a bad or
cut header, or at the end of the blocks for a missing or invalid trailer.
Final zero padding is accepted. Other trailing bytes give `isTrailing`
with `used` just after the last verified member.

Raises nothing.

## nimDeflate/inflate

### `InflateStatus`

```nim fragment
InflateStatus = enum
  isOk, ## the stream is complete. A fixed buffer is exactly full, and growing output
         ## can be shorter than the limit.
  isBadHeader,              ## invalid zlib or gzip header, or a preset dictionary
  isBadBlockType,           ## a block of type 3
  isBadStored,              ## a stored block whose length and its complement differ
  isBadTable, ## a dynamic block with too many codes, no end-of-block code, a code set that is
               ## over-subscribed or incomplete, or a bad repeat
  isBadCode,                ## a bit pattern or symbol that no code gives
  isBadDistance,            ## a match reaching before the current stream or member
  isTruncated,              ## the input ends before the header or final Deflate block is complete
  isNoChecksum,             ## missing or incomplete zlib or gzip trailer
  isBadChecksum,            ## wrong checksum or gzip member size
  isTooLong,                ## the stream exceeds the buffer size or output limit
  isTooShort,               ## the stream ends before filling the buffer (fixed buffer only)
  isTrailing                 ## unexpected bytes follow a verified stream
```

The outcome of one stream. Compressing ends in `isOk` only.

### `InflateResult`

```nim fragment
InflateResult = object
  status*: InflateStatus     ## outcome of the decode
  written*: int              ## bytes written, unverified on `isNoChecksum` or `isBadChecksum`
  used*: int                 ## bytes of the input consumed (to where the stream ended or failed)
```

The status and byte counts for a fixed buffer.
When `ok` is false, treat the buffer as partial or unverified, with two
exceptions: on `isTrailing`, and on `isTooShort` for zlib and gzip, the first
`written` bytes are the whole output, verified by its checksum. Raw Deflate
has no checksum: a damaged stream can give `isTooShort`, or `isOk`, with wrong
bytes. A record that follows the stream starts at `src[used]` on `isTrailing`
and `isTooShort`, and for raw Deflate also on `isOk`. `gunzipInto` reads a
following gzip member into the result and takes zeros up to the end as padding.

### `Inflated`

```nim fragment
Inflated = object
  status*: InflateStatus     ## outcome of the decode
  data*: seq[byte]           ## decoded bytes, possibly partial or unverified on failure
  used*: int                 ## input bytes consumed up to the end of the stream or the failure
```

The result of `inflate`, `inflateRaw` or `gunzip`.
When `ok` is false, treat `data` as partial or unverified, unless the status
is `isTrailing`: `data` then holds a verified result. A record that follows
the stream starts at `src[used]` when the status is `isOk` for `inflateRaw`,
or `isTrailing` for `inflate` and `gunzip`. `gunzip` reads a following gzip
member as part of the same result and takes zeros up to the end as padding,
so they leave the status `isOk`.

### `describe`

```nim fragment
func describe(s: InflateStatus): string
```

Returns a short English description of `s`, to show a person or write to a
log. The words may change in any release, so to choose what the program does,
compare the status, not this text. For `isBadHeader`, `isBadBlockType` and
`isBadStored` they also say that this may be the wrong decoder for the data.

Raises nothing.

### `ok`

```nim fragment
func ok(r: InflateResult): bool
```

Returns true when the status is `isOk`: the stream is complete, it filled the
buffer exactly, and its zlib or gzip checksum matched. Raw Deflate has no
checksum, so damaged input can still give true.

Raises nothing.

### `ok`

```nim fragment
func ok(r: Inflated): bool
```

Returns true when the status is `isOk`: `data` is the whole output of a
complete stream, and its zlib or gzip checksum matched. Raw Deflate has no
checksum, so damaged input can still give true.

Raises nothing.

### `inflateRawInto`

```nim fragment
proc inflateRawInto(src: openArray[byte]; dst: var openArray[byte]): InflateResult
```

Decodes the raw deflate stream `src` (RFC 1951, no zlib header) into `dst`.
`written` and `used` say how far it got; `isOk` means the final block ended
with `dst` exactly full. Bytes after the final block are not looked at.
`src` and `dst` must not overlap.

Raises nothing.

### `inflateInto`

```nim fragment
proc inflateInto(src: openArray[byte]; dst: var openArray[byte]): InflateResult
```

Decodes the zlib stream `src` (RFC 1950) into `dst`, which the caller sizes to
exactly what the stream must give. Never writes past `dst`; `isOk` only when
the stream gives exactly `dst.len` bytes, its Adler-32 matches and nothing
follows it. On `isTooShort` `written` bytes are valid. `isNoChecksum` means
the final block ended with a missing or incomplete checksum, even when the
output is shorter than `dst`. `written` gives the length of the complete,
unverified output, and `used` marks the end of the blocks. `isTrailing`
means `written == dst.len` and the checksum was verified, so a caller that
accepts padding after the stream may use the buffer. A short output with a
valid checksum and following bytes gives `isTooShort`.
`src` and `dst` must not overlap.

Raises nothing.

### `inflateRaw`

```nim fragment
proc inflateRaw(src: openArray[byte]; limit: int; sizeHint = 0): Inflated
```

Decodes the raw deflate stream `src` (RFC 1951, no zlib header) to at most
`limit` bytes. Negative limits count as zero. On failure `data` holds the
bytes decoded so far, including the full prefix up to the limit on `isTooLong`.
A positive `sizeHint` reserves up to `min(limit, src.len * 1032)` bytes.
Smaller estimates grow as needed. Zero and negative hints reserve nothing.
The returned sequence keeps at most about twice its length in capacity.
Bytes after the final block are ignored. `used` tells where they start.

Raises nothing.

### `inflate`

```nim fragment
proc inflate(src: openArray[byte]; limit: int; sizeHint = 0): Inflated
```

Decodes the zlib stream `src` (RFC 1950) to at most `limit` bytes, with the same
`limit` and the same bytes on failure as `inflateRaw`. A missing or incomplete
checksum (`isNoChecksum`) or a wrong checksum (`isBadChecksum`) leaves all of the
output in `data`, unverified. `used` marks the end of the blocks in both cases.
`isTrailing` means bytes follow a complete stream with a valid checksum.
As in `inflateRaw`, a positive `sizeHint` estimates the decoded byte count.
The initial allocation is capped by `limit` and `src.len * 1032`.

Raises nothing.

## nimDeflate/pieceblocks

### `FeedState`

```nim fragment
FeedState = enum
  fsNeedInput,              ## offer input
  fsNeedOutput,             ## offer room
  fsDone                     ## read `status`
```

What the caller can do after a call of `feed`.

## nimDeflate/pieces

### `DeflateFormat`

```nim fragment
DeflateFormat = enum
  dfRaw, ## raw Deflate, no header or checksum. A decoder leaves bytes after the final
          ## block to the caller
  dfZlib,                   ## zlib. A decoder needs `final` after the trailer; another byte is `isTrailing`
  dfGzip ## gzip. A `Deflater` writes one member; a decoder reads all, and zero padding
         ## at the end
```

The format of a stream.

### `FeedResult`

```nim fragment
FeedResult = object
  state*: FeedState ## `fsNeedInput`: offer more input, or `final` with empty input.
                    ## `fsNeedOutput`: offer fresh room and the unconsumed suffix with the
                    ## same `final` flag. `fsDone`: read `status`, always `isOk` from a `Deflater`.
  consumed*: int             ## Input bytes accepted in this call.
  written*: int ## Output bytes written in this call. Take them on every return, also
                ## when a decode ends in `isNoChecksum`. Decoded bytes are unverified until
                ## `status` is `isOk` or `isTrailing`.
  used*: int64 ## Input bytes since initialization. Compressing, all that were taken. Decoding,
               ## the offset reached, with wrapper failures marked at their start. With
               ## `dfZlib` and `dfGzip` that stays 0 until the header is complete and accepted,
               ## so a caller who may start again with another format keeps what it fed
               ## while `used` is 0.
  total*: int64              ## Output bytes since initialization.
```

Progress in one call and cumulative stream counts, decoding or compressing.

### `Inflater`

```nim fragment
Inflater = object
```

Holds the decoder and its history inline. Assignment copies progress.
A default value starts a raw stream with a zero-byte output limit.

### `status`

```nim fragment
func status(r: FeedResult): InflateStatus
```

The outcome when `state` is `fsDone`. Before that, and on a default
`FeedResult`, it is `isTruncated`, never `isOk`.

Raises nothing.

### `ok`

```nim fragment
func ok(r: FeedResult): bool
```

True when the stream is complete, and a decoded one verified: `state` is `fsDone`
and `status` is `isOk`.

Raises nothing.

### `initInflater`

```nim fragment
proc initInflater(format: DeflateFormat; limit: int64): Inflater
```

Starts a stream with the given output byte limit. Negative limits count as zero.
The limit for gzip covers all members.

Raises nothing.

### `feed`

```nim fragment
proc feed(s: var Inflater; src: openArray[byte]; dst: var openArray[byte];
          final = false): FeedResult
```

Decodes as far as input and room in `dst` allow. `src` and `dst` must not
overlap. Advance by
`consumed` and take `written` bytes on every return; they stand at the
start of `dst`. On `fsNeedInput` all of `src` was taken: offer more input
or signal `final` with empty input. On `fsNeedOutput`, offer fresh room
and the unconsumed suffix with the same `final` flag. Raw streams leave
any suffix to the caller. Zlib and gzip require `final` for `isOk`. Gzip
checks all members and may accept tentative padding or the first magic
byte of a new member ahead of `used`. After `fsDone`, subsequent calls
return the same outcome and zero deltas.

Raises nothing.

## nimDeflate/textforms

### `deflate`

```nim fragment
proc deflate[C: char](src: openArray[C]; level: range[0 .. 9] = 6): seq[byte]
```

`deflate` for text. Reads its bytes in place.

Raises nothing.

### `deflateRaw`

```nim fragment
proc deflateRaw[C: char](src: openArray[C]; level: range[0 .. 9] = 6): seq[byte]
```

`deflateRaw` for text. Reads its bytes in place.

Raises nothing.

### `gzip`

```nim fragment
proc gzip[C: char](src: openArray[C]; level: range[0 .. 9] = 6): seq[byte]
```

`gzip` for text. Reads its bytes in place.

Raises nothing.

### `addDeflate`

```nim fragment
proc addDeflate[C: char](dst: var (string | seq[byte]); src: openArray[C];
                         level: range[0 .. 9] = 6)
```

`addDeflate` for text. Copies the input first if it shares storage with `dst`.

Raises nothing.

### `addDeflateRaw`

```nim fragment
proc addDeflateRaw[C: char](dst: var (string | seq[byte]); src: openArray[C];
                            level: range[0 .. 9] = 6)
```

`addDeflateRaw` for text. Copies the input first if it shares storage with `dst`.

Raises nothing.

### `addGzip`

```nim fragment
proc addGzip[C: char](dst: var (string | seq[byte]); src: openArray[C];
                      level: range[0 .. 9] = 6)
```

`addGzip` for text. Copies the input first if it shares storage with `dst`.

Raises nothing.

### `inflate`

```nim fragment
proc inflate[C: char](src: openArray[C]; limit: int; sizeHint = 0): Inflated
```

`inflate` for text. Reads its bytes in place.

Raises nothing.

### `inflateRaw`

```nim fragment
proc inflateRaw[C: char](src: openArray[C]; limit: int; sizeHint = 0): Inflated
```

`inflateRaw` for text. Reads its bytes in place.

Raises nothing.

### `gunzip`

```nim fragment
proc gunzip[C: char](src: openArray[C]; limit: int; sizeHint = 0): Inflated
```

`gunzip` for text. Reads its bytes in place.

Raises nothing.

### `inflateInto`

```nim fragment
proc inflateInto[C: char](src: openArray[C]; dst: var openArray[byte]): InflateResult
```

`inflateInto` for text. Reads its bytes in place. To decode into a `string`,
size it first and pass `text.toOpenArrayByte(0, text.high)` as `dst`. It must
not overlap `src`.

Raises nothing.

### `inflateRawInto`

```nim fragment
proc inflateRawInto[C: char](src: openArray[C]; dst: var openArray[byte]): InflateResult
```

`inflateRawInto` for text. Reads its bytes in place. A `string` serves as `dst` as with
`inflateInto`, and must not overlap `src`.

Raises nothing.

### `gunzipInto`

```nim fragment
proc gunzipInto[C: char](src: openArray[C]; dst: var openArray[byte]): InflateResult
```

`gunzipInto` for text. Reads its bytes in place. A `string` serves as `dst` as with
`inflateInto`, and must not overlap `src`.

Raises nothing.

### `feed`

```nim fragment
proc feed[C: char](s: var Inflater; src: openArray[C]; dst: var openArray[byte];
                   final = false): FeedResult
```

`feed` for text. Reads its bytes in place. A `string` serves as `dst` as with
`inflateInto`, and must not overlap `src`.

Raises nothing.

### `feed`

```nim fragment
proc feed[C: char](s: var Deflater; src: openArray[C]; dst: var openArray[byte];
                   final = false): FeedResult
```

`feed` for text. Reads its bytes in place. A `string` serves as `dst` through
`toOpenArrayByte`, as with `inflateInto`, and must not overlap `src`.

Raises nothing.

### `crc32`

```nim fragment
func crc32[C: char](data: openArray[C]; previous = 0'u32): uint32
```

`crc32` for text. Reads its bytes in place.

Raises nothing.

### `adler32`

```nim fragment
func adler32[C: char](data: openArray[C]; previous = 1'u32): uint32
```

`adler32` for text. Reads its bytes in place.

Raises nothing.

### `toString`

```nim fragment
func toString(r: Inflated): string
```

Returns a copy of `data` as text, whatever the status. Check `ok` to know
whether the bytes are complete and verified.

Raises nothing.
