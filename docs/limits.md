# Limits and errors

## Supported streams

`initInflater` and `feed` decode a stream in pieces, so neither input nor output has to
fit in memory; see [Unpack a large file](guide/large-files.md). `initDeflater` and
`feed` compress one the same way; see [Compress a large file](guide/compress-large.md).
Every other call but `flush` takes its whole input at once. Preset dictionaries are
unsupported: a zlib stream that needs one cannot be decoded.
More than 4 GiB in one stream has been tried in pieces, on 64-bit Linux: `nim big` sends
4.5 GiB of made-up data through a `Deflater` at level 1 straight into an `Inflater`, as raw
Deflate, zlib and gzip.
The decoders read stored, fixed-Huffman and dynamic-Huffman blocks.
There are and will be no calls for ZIP or tar archives (use an archive library), none that
guess the format ([choose the decoder](#the-wrong-decoder)) and none that read or write a
`File`, a `std/streams` object or an async socket. Your program does that and passes the
bytes on, as those two pages show.

## Systems and Nim versions

The library needs Nim 2.2.0 or newer. Supported targets are 64-bit Linux, Windows and
macOS, and 32-bit Linux.

Its tests run with Nim's default memory manager, ORC, and on Nim 2.4.4 also with
`--mm:arc`, `--mm:atomicArc` and `--mm:refc`. `--mm:refc` needs Nim 2.4: on 2.2.0 the
library does not compile with it ("undeclared routine: 'setLenUninit'"). It has two
limits:

- `inflate`, `inflateRaw` and `gunzip` do not compile in a `const` ("attempt to access a
  nil address"). `inflateInto` and its siblings, and an `Inflater`, do.
- Save a running `Deflater` in a `var`, not a `let`. Going on later through a `var`
  made from that `let`, after the original has been fed again, stops with a Defect
  (`AssertionDefect`, or `IndexDefect` in a debug build) or gives wrong bytes: the
  two share their sequences. Saved in a `var`, it is right.

Decoding gives the same results on any input in debug, release and `-d:danger` builds.
Compressing gives the same bytes in all three. All three stop at a
[level that is not 0 to 9](#common-mistakes).

A `const` can compress with the whole-buffer calls, or hold a `crc32` or `adler32`, from
Nim 2.2.0, but decoding in one, or using a `Deflater`, needs Nim 2.4: Nim 2.2 stops with
`cannot 'importc' variable at compile time; c_memcpy`.

A program compiled for `x86-64-v3` needs a processor that supports that
target, including AVX2. The tests run built for it, on Linux. On older
processors it can stop with an illegal instruction. The program assumes CPU
support at startup. On 64-bit Windows, use Clang or Zig CC for this target.
MinGW's GCC can misalign the stack for AVX and crash, so omit the flag with
that compiler.
[GCC bug 54412](https://gcc.gnu.org/bugzilla/show_bug.cgi?id=54412)
tracks the fix in GCC 17.

## Output and buffers

Use `limit` to give a growing decoder the maximum number of decoded bytes
you can accept. Negative limits count as zero. An empty decoded stream can
succeed at zero. With a zero or negative `sizeHint`, allocation waits for the
first output byte. A positive hint reserves space up to the output limit and
the input's maximum expansion.

Pass a separate destination of the exact expected size to a fixed-buffer
decoder. These calls allocate no heap memory. An empty buffer can accept an
empty decoded stream. For these calls and for `feed`, input and output must not
overlap, also when the output buffer is a `string`.

`addDeflate`, `addDeflateRaw` and `addGzip` append straight to a `string` or a `seq[byte]`.

## What a status means

Both forms report an `InflateStatus` in `status` and the input byte count in `used`.
`InflateResult.written` counts bytes placed in a fixed buffer. `Inflated.data.len`
counts the returned bytes, including partial output on failure.
`ok` returns true for either result type when its status is `isOk`.

`feed` reports the same statuses in a `FeedResult`. Its `status` is the outcome once
`state` is `fsDone` and `isTruncated` before that; `ok` is true only then and with
`isOk`. Its `used` and `total` count the whole stream, `consumed` and `written` one
call. It never gives `isTooShort`. Compressing cannot fail: a `Deflater` ends in `isOk`.

Use `describe(status)` for a short diagnostic.

| Status | What happened | What to do |
|---|---|---|
| `isOk` | The stream is complete. A fixed buffer is exactly full. | Use the decoded bytes. |
| `isBadHeader` | The zlib or gzip header is invalid, or zlib requests a preset dictionary. | First check [the decoder against the format](#the-wrong-decoder). If they match, reject the input or use a dictionary-aware decoder if required. |
| `isBadBlockType` | A block uses the reserved Deflate block type. | First check [the decoder against the format](#the-wrong-decoder). Reject the stream only if they match. |
| `isBadStored` | A stored block's length check does not match the bitwise complement of its length. | First check [the decoder against the format](#the-wrong-decoder). Reject the stream only if they match. |
| `isBadTable` | A dynamic block declares too many codes, omits the end-of-block code, defines an over-subscribed or incomplete Huffman code set, or has an invalid code-length repeat. | Reject the stream. |
| `isBadCode` | The bit pattern or symbol has no valid code. | Reject the stream. |
| `isBadDistance` | A match reaches before the start of this stream or gzip member. | Reject the stream. |
| `isTruncated` | The input ends inside a header or before the end of the final Deflate block. | Supply the complete compressed input. |
| `isNoChecksum` | The final block ended and the zlib checksum or gzip trailer is missing or incomplete. | Obtain the missing bytes. Treat the decoded output as unverified. |
| `isBadChecksum` | The Adler-32, CRC-32 or gzip member length differs from the decoded output. | Reject the output, or treat it as unverified if your format allows that. |
| `isTooLong` | The output would exceed the buffer size or output limit. | Check the expected size. Retry only if you can accept a larger bound. |
| `isTooShort` | The stream ended before filling the fixed buffer. | Check the expected size or use a growing decoder with a limit. |
| `isTrailing` | Unexpected bytes follow a verified zlib stream or gzip member. | Use `used` to locate the suffix and check whether your format permits it. |

- `isTooLong` means the output would exceed the bound. A growing destination
  returns the entire prefix up to the limit, even within an overlapping match
  or a stored block. A fixed destination leaves the whole offending match or
  stored block unwritten. `feed` writes exactly up to its limit, like a growing destination.
- `isTruncated` means the input ended inside a zlib or gzip header or
  before the end of the final Deflate block. A growing destination keeps
  available stored bytes. If they exactly reach the limit and the block is
  incomplete, the result is still `isTruncated`. A fixed destination checks
  room for the declared block first.
- Reading `data` before checking the status can pass partial or unverified
  bytes to the next step. Check `ok` before using the result. On failure,
  `data` holds the bytes decoded so far.

## The wrong decoder

Each format has its own decoder, and no call guesses the format. `feed` takes the format
in `initInflater`, and each column below covers that format there too. Find your input's row
and retry with a decoder in the column marked **decodes**. The table shows the usual
results for valid streams with a large enough limit or an exact-size buffer.

| The input is | `inflate`, `inflateInto` | `inflateRaw`, `inflateRawInto` | `gunzip`, `gunzipInto` |
|---|---|---|---|
| zlib (often starts `78 01`, `78 5e`, `78 9c` or `78 da`) | decodes | `isBadStored` | `isBadHeader` |
| gzip (starts `1f 8b`) | `isBadHeader` | `isBadBlockType` | decodes |
| raw Deflate (no wrapper header) | `isBadHeader` | decodes | `isBadHeader` |

A zlib stream can pass the raw decoder's stored block length check by chance, and raw
Deflate can resemble a zlib header. Use the enclosing format to choose the decoder,
since the status alone cannot identify the input.

`1f 8b` suggests gzip: check the result of `gunzip`. Raw Deflate has no signature.

## Common mistakes

- Relying on `sizeHint` for a cap only sets the initial allocation. Set `limit`
  from a bound your application can afford, independently of any size field in
  untrusted input. Use a size from that field as a hint within your bound.
- Passing a buffer larger than the decoded output to an `Into` call can give
  `isTooShort` even for a valid stream. Pass a buffer of the exact decoded size,
  or use the growing decoder with a limit if you only know the maximum.
- Comparing compressed bytes across versions or libraries can flag valid output
  as different; compare statuses and decoded bytes instead, as in
  [A test that holds](stability.md#a-test-that-holds).
- Passing a `level` from your program's settings unchecked stops the program with a
  `RangeDefect` when it is not 0 to 9. This holds in every build, also with `-d:danger` or
  `--rangeChecks:off`, and nothing is written before it. In a `const` the compiler stops.
  Check the number before the call.
- Budgeting only for one output buffer can underestimate peak memory. During
  growth or a final trim, the old and new buffers can coexist. An exact
  `sizeHint` avoids those copies on a successful decode. See the
  [allocation rules](architecture.md#threads-and-data-ownership).

## Checksums and trailing bytes

- Treating `isNoChecksum` or `isBadChecksum` as a cut Deflate block can discard
  complete output. All blocks of that zlib stream or gzip member were decoded.
  The checksum trailer is missing, incomplete or wrong. For gzip, members after
  the failing one are not decoded. A reader may choose to accept the unverified
  output when its format allows it. Many PDF files contain zlib streams with a
  missing or incomplete checksum and complete decoded data.
- For raw Deflate, `used` marks the byte boundary after the final block. Following
  bytes are ignored.
- For zlib, `isNoChecksum` means the final block ended with fewer than four bytes
  of Adler-32. `isBadChecksum` means the checksum differs from the output's. Both
  statuses leave all decoded bytes unverified and `used` at the byte boundary
  after the final block. This also applies when the output is shorter than the
  fixed buffer. `written` gives its length.
- For zlib, `isTrailing` means bytes follow a complete stream with a valid checksum.
  `used` includes the checksum and excludes the extra bytes. A short fixed-buffer
  result with a valid checksum stays `isTooShort` even when bytes follow it.

## Gzip members

A file contains one or more members. Empty input gives `isTruncated`. An empty
member is valid even at the output limit. Both forms count the combined output
for the limit or buffer size, and `sizeHint` estimates that same total.

- A bad magic byte, method other than 8, reserved flag or wrong header CRC gives
  `isBadHeader`, even if later bytes are missing. The decoder skips the extra
  field, name and comment, and checks the low 16 bits of CRC-32 when present.
  A bad or cut header leaves `used` at the start of the member.
- A trailer shorter than eight bytes gives `isNoChecksum`. A mismatch in the
  member CRC-32 or its uncompressed size modulo 2^32 gives `isBadChecksum`.
  Both leave `used` at the end of the blocks. On any failure the output
  includes earlier members and the decoded prefix of the failing member.
- After a member, `1f 8b` or a lone final `1f` begins the next header. A suffix
  of zero bytes counts as padding and is included in `used`. Any other suffix,
  even zeros followed by another member, gives `isTrailing` with `used` before
  the suffix. A short fixed buffer result takes precedence as `isTooShort`.
