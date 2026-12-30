# nimDeflate architecture

## Modules

- `src/nimDeflate.nim` re-exports the decoding and encoding APIs, including those that work
  in pieces, one name at a time.
- `src/nimDeflate/textforms.nim` gives each call a second form for input held as text,
  which passes the same bytes on, and `toString` for a result.
- `src/nimDeflate/inflate.nim` decodes raw Deflate blocks and validates the zlib
  wrapper.
- `src/nimDeflate/pieceblocks.nim` resumes raw Deflate blocks with caller-owned buffers and a 32 KiB history ring.
- `src/nimDeflate/pieces.nim` drives that block decoder for raw Deflate, zlib and
  gzip streams supplied in pieces.
- `src/nimDeflate/piecegzip.nim` reads gzip headers and trailers across buffer
  boundaries and tracks each member's CRC-32 and size.
- `src/nimDeflate/private/inflatekernel.nim` provides the bit reader, Huffman symbol
  decoder and fast loop used by `inflate` and `pieceblocks`.
- `src/nimDeflate/hufftables.nim` builds the decoder's Huffman tables, including
  the fixed tables at compile time.
- `src/nimDeflate/adler32.nim` computes Adler-32 in one call or continues a checksum
  over successive pieces. Short inputs use a byte loop. Larger inputs use the same
  32-lane loop in every build and fold the lanes once per batch of up to 5,552 bytes.
- `src/nimDeflate/gunzip.nim` reads gzip members using `inflate` and `crc32`.
- `src/nimDeflate/crc32.nim` computes CRC-32 in 16-byte blocks using 16 KiB
  of tables built at compile time. It reuses those tables for shorter inputs
  and can continue an earlier checksum.
- `src/nimDeflate/deflate.nim` compresses a whole buffer block by block and adds the
  wrappers for zlib streams and gzip members.
- `src/nimDeflate/deflater.nim` compresses raw Deflate, zlib and gzip streams a buffer at
  a time.
- `src/nimDeflate/private/deflatekernel.nim` provides the match search, the tokens of a
  block and the block writer used by `deflate` and `deflater`.
- `src/nimDeflate/huffman.nim` builds the encoder's Huffman codes and writes bits.
- `tests/utils/deflatewrite.nim` writes fixtures. `tests/utils/inflateref.nim` is the
  byte-at-a-time reference used to compare status, counts, and destination bytes.
- `tests/fuzz/finflate.nim` is the decoder's libFuzzer target. It and
  `tests/tfuzzinflate.nim` share `tests/utils/inflateprobe.nim`, which compares zlib and raw Deflate
  with the reference and the gzip forms with each other and reads raw streams back from gzip
  members.
- `tests/fuzz/fdeflate.nim` is the compressor's libFuzzer target. It and
  `tests/tfuzzdeflate.nim` share `tests/utils/deflateprobe.nim`, which reads back what
  the zlib and raw Deflate writers wrote.
- `tests/fuzz/fpieces.nim` is the libFuzzer target of decoding in pieces. It and
  `tests/tfuzzpieces.nim` share `tests/utils/piecesprobe.nim`, which feeds a stream with the
  limit and the cuts that the input asks for and compares status, bytes and counts with the
  whole-buffer calls.
- `tests/fuzz/fdeflater.nim` is the libFuzzer target of compressing in pieces. It and
  `tests/tfuzzdeflater.nim` share `tests/utils/deflaterprobe.nim`, which feeds a `Deflater`
  with the data, the cuts and the flushes that the input asks for. Without a flush it
  compares the bytes with the whole-buffer calls. With flushes it compares them with an
  uncut stream flushed at the same places, which an `Inflater` reads back at each flush.
- `tests/utils/proberooms.nim` holds what the two probes of calls in pieces share: the sizes
  an input asks for, output room that shows a write past its end, and the checks on one call.
- `tests/tester.nim` is the test runner behind `nim test`, `nim testRelease` (release and danger
  builds) and `nim asan`. It compiles and runs every `tests/t*.nim` in a process of its own; its
  header lists the options. The tasks build the tester in separate `bin/tester-build-<n>` folders
  and publish the finished executable as `bin/tester-task-<hash>`. The hash includes the tester's
  source, settings, compiler and checkout. `tests/tester.nims` sets the compiler cache for manual
  builds.
- `tests/ttester.nim` tests one runner at a time, `tests/ttesterpairs.nim` runners side by side,
  `tests/ttesterprocs.nim` how a runner starts and ends processes, and `tests/ttasks.nim` the
  three tasks of `config.nims`.
- `tools/fuzz.nim` is `nim fuzz`: it builds the targets, seeds them and runs them side by side.
- `tests/tfuzztargets.nim` runs `nim check` on every fuzz target, in each build that its header
  names.
- `tools/realfiles.nim` is `nim realfiles -- FOLDER...`, run by hand before a release: it reads
  the `.gz` and PNG files in the folders with every reading call, writes each content back and
  reads it again. A file over 1 GiB, or too large for the free memory, is named, not
  checked. `tests/trealfiles.nim` checks the program on files it makes itself.
- `tools/big.nim` is `nim big`, run by hand before a release: 4.5 GiB of made-up data in each
  format go through a `Deflater` straight into an `Inflater`, so that the counts pass 2^32: all
  of them for raw Deflate, whose data does not pack; for zlib and gzip only those of the
  unpacked bytes. It takes minutes and no test runs it.

## Layers and import rules

`inflate` imports `hufftables`, `adler32` and `private/inflatekernel`. The kernel also
imports `hufftables`. `pieceblocks` imports `hufftables`, `inflate` (for the status) and
the kernel. The raw decoder reads stored, fixed and dynamic blocks. The
whole-buffer zlib entry points check the wrapper header, delegate to the raw
decoder, and validate Adler-32 and the end of the stream.

`pieces` uses `pieceblocks`, `adler32` and `piecegzip` to decode into successive buffers.
The caller advances input by `consumed` and takes the `written` bytes on each
call. `used` is the stream offset reached and can lag accepted input while a
field is incomplete. A bad zlib header leaves `used` at zero. A missing or
wrong checksum leaves it at the end of the blocks.

For a match outside the fast loop, the block reader reads its length extras,
distance symbol and distance extras in one pass. If the input ends mid-match,
the reader saves the bit buffer and the field to resume.

The raw stream ends at the final block, leaving any suffix available to the
caller. For zlib, the decoder checks both header bytes together, refuses
preset dictionaries, and updates the checksum over the output of each call.
It accepts the trailer byte by byte. After a valid trailer it waits for
`final` or reports `isTrailing` if another byte arrives. Take the written
bytes on every return, also when the stream ends in `isNoChecksum`. Until
`isOk` they are unverified.

For gzip, the decoder skips optional header fields without storing them and
checks the header CRC when present. Each member starts with empty history, a
new CRC-32, and a length counted modulo 2³². The output limit and total span
all members. After a verified trailer, the decoder holds a split magic byte
or accepts tentative zero padding. It reports `isOk` only on `final`. A bad or
cut member header leaves `used` at the member start. A bad or short trailer
leaves it at the end of the blocks. A nonzero suffix other than a new member
gives `isTrailing` at the end of the last verified trailer.

`decodeBlocks` starts a fresh match history at the supplied output offset and
leaves spare space in the destination. The raw wrapper trims a growing sequence
or checks that the fixed buffer is full.

Huffman blocks have two loops. A fast one, without bounds checks, runs while at least 8
input bytes and 258 bytes of output room remain. A checked one decodes everything else and
decides every failure.

Decoding in pieces hands the fast loop its `History`, the ring that holds the member's
last 32 KiB from earlier calls. This is a choice at compile time, so the whole-buffer
calls contain none of it. A match that starts before the current output is copied from the
ring when its whole source lies there in one unbroken part. The routine that copies checks
the bytes held, the end of the ring and the output room first. A match that wraps around
the ring's end or runs on into the current output is left, symbol unread, to the checked
loop. So is one that reaches back too far.

Both loops look a code up in a first-level table indexed with as many bits as the longest
code of its set has, at most 10. Only those entries are filled, and longer codes are
decoded bit by bit in the checked loop.

A table is not cleared before it is built. One pass over the codes sets the entries of
both loops. Only when a set leaves a pattern without a code, or has a code longer than 10
bits, are the entries a lookup can reach set to 0 first. No lookup may read another one: it
holds what an earlier block left there, or nothing that was ever written. The sanitizer run
(`nim asan`, which defines `nimDeflateSanitize`) shows a lookup that does. In that build
alone `build` first fills the table with wrong entries, each a valid code, so such a read
gives a wrong result nearly always (symbol 0 in one bit is right by chance in a few small
codes) and a test fails, in every block and in both decoders.

`gunzip` imports `inflate` and `crc32`. `deflate` imports `huffman`, `adler32`, `crc32`
and `private/deflatekernel`. That kernel also imports `huffman`. `deflater` imports the
kernel, `huffman`, both checksums, `deflate` for the headers and the check of the level
and, for the format and the result, `pieces`. `textforms` imports both checksums, `deflate`,
`deflater`, `inflate`, `gunzip` and `pieces`. The library otherwise depends only on the Nim
standard library. The public
facade imports `inflate`, `gunzip`, `deflate`, `deflater`, `pieces`, `textforms` and, for
`FeedState`, `pieceblocks`, and exports `crc32` and `adler32` from the checksum modules. The
Huffman helpers and the `Update` forms of the checksums stay internal.

Level 0 emits stored blocks. At levels 1 through 9, the encoder compares the bit
cost of storing the bytes (including alignment), using fixed Huffman codes, and
using Huffman codes fitted to the block (including their header). Ties favor
stored blocks, then fixed codes.

## Threads and data ownership

Each call runs synchronously. The caller owns the compressed bytes and any
buffers passed to the decoder. The whole-buffer decoder specializes the block
readers at compile time for two destinations. Between calls, `Inflater` keeps
the stream state and history in the caller's value, with no heap allocation or
references to input or output buffers.

See [Limits and errors](limits.md) for the behavior of both destinations.

A positive `sizeHint` reserves `min(sizeHint, max(0, limit), src.len * 1032)` bytes
up front.
Deflate can produce at most 258 bytes from a two-bit length and distance pair,
or 1032 bytes per input byte. The decoder checks the bound by division before
multiplying. An exact hint avoids growth and copying. An underestimate grows
normally. The hint never changes the status, decoded bytes or input consumed.

Only the checked loop grows the sequence for literals and matches. Stored blocks
reserve space only for bytes present in the input and within the limit. When one
needs more room, the decoder reads the headers of the stored blocks that follow
and makes room for the whole run, so data that did not compress is not moved again.
Growth normally doubles the space, or makes room for the current write or run if
it needs more.
A literal that finds no room left asks for 128 bytes; the limit and the input's bound may allow less.
The last growth uses an exact allocation if doubling would exceed either bound.
If capacity exceeds twice the decoded length, the decoder copies just the decoded
bytes into a new sequence, even on failure. During growth or this final copy,
the old and new allocations can coexist.
The fast loop borrows the buffer only while its size stays fixed.

Growing the target of an append call can move it. A source that begins inside the
target is therefore copied before the first byte is appended. The encoder compares
addresses to find out. A `const` has none, so there it always copies.

`Deflater` keeps its state in the caller's value too, but on the heap, reserved by the
first `feed` or `flush`: 558,613 bytes, or 196,623 at level 0, however long the input.
Without a `flush` its bytes are those of `deflateRaw`, `deflate` or `gzip`, because the
match search never sees less input than it would there. A step of the search starts only
when 514 bytes lie ahead or the input has ended. Input goes through a buffer of 128 KiB.
When that is full, the bytes no match and no stored block can need are dropped, in whole
windows of 32 KiB, and every position in the tables moves back by as much. Positions
therefore stay small, and a position keeps its place in the ring of back links. A finished
block waits in the value until the caller has given room for all of it. The header waits
there first, and the trailer goes with the last block. The headers are cut at compile time
from what `deflate` and `gzip` write, and the checksum runs over the input as it enters
the buffer.

`flush` ends the open block at the last byte in the buffer, as the end of the input would,
but does not mark it as the last. An empty stored block follows, and its padding ends the
output on a whole byte. The value remembers a flush until both are written, so neither a
short `dst` nor a `feed` in between can lose or repeat it. The search just before a flush
sees less input than in the whole-buffer calls, so the bytes differ from there on. The
tables stay, and later matches reach back over the flush.

The same block writer serves all six encoding calls and `Deflater`. It tracks pending bits
independently of the destination length and pads the final block to a byte boundary.
The cost of a block is known before it is written, so the writer grows the output once for
each block and then stores eight bytes at a time. Up to eight bytes more than the block
needs are taken for the last store and given back. Each store checks the room that is left,
in `-d:danger` builds too: a wrong cost would stop the program with an `AssertionDefect`.
The bytes of a stored block are copied in one go.

The zlib encoder writes a two-byte header and a four-byte Adler-32 checksum.
Each gzip call writes one member. A fixed 10-byte header records Deflate, zero
flags, a zero timestamp and extra flags, and OS 255 (unknown). The trailer stores
the CRC-32 and the input length modulo 2^32 as two little-endian 32-bit integers.
Calling `addGzip` again on the same destination appends another member.

Levels 1 through 9 keep 32,768 hash buckets and a ring of back links across blocks.
The ring rounds the input length up to a power of two, with at least one and at
most 32,768 entries. Both tables store one-based positions in 16 bits for inputs
up to 65,536 bytes, in 32 bits below 2 GiB and in 64 bits for larger inputs. A
`Deflater` always uses 32 bits. A block ends after 16,383 tokens,
finishing any lazy match already in progress. A block covering more than
65,535 input bytes always costs fewer bits with fixed codes than as stored
bytes. Level 0 skips both tables and the token buffer and stores up to 65,535
bytes per block.

From level 4 on, both immediate and lazy searches take a three-byte match only
within 4,096 bytes, zlib's own cutoff. The limit is the same for every block and
every kind of data. Levels 1 through 3 make no lazy search and take three-byte
matches at any distance, as zlib does. Limiting them there makes small and noisy
images larger. The fast loop uses the same hash to search and then index the
current position. At every level, indexing consecutive positions rolls the
three-byte key by loading one new byte at a time.
A search at levels 1, 2 and 3 tries at most 4, 8 and 16 earlier positions. At
level 3 that is half as many as zlib tries.

At level 1 the tables keep only the first and the last position of a match longer than
4 bytes. Most of those between would never be looked at. zlib's level 1 keeps the first
alone; with the last one text comes out about 1% smaller, and zeros less than a quarter
as large.

At levels 2 and 3, a match longer than 64 bytes that copies from at most 30
bytes back is a run of a short pattern. The tables keep its first position and the last
32, which hold every three-byte sequence of the run. Skipping the middle saves time.
zlib's levels 2 and 3 leave out the inside of any match longer than 5 or 6 bytes. Doing
so here makes repeated records and text larger.

Levels 1 through 3 search less where nothing matches. After 256 literals in a row, a
search that finds nothing steps over one byte, after 512 over two, and so on up to 16; the
next match ends that. The bytes stepped over go into the tables all the same, so a later
repeat of them can be found: one of 19 bytes or more loses at most its first 16, which go
out as literals, and a shorter one can be missed whole. The count goes on from block to
block, and over the calls of a `Deflater`.

At levels 6 and 7, a match of at least eight bytes cuts the next lazy search
to a quarter of the usual depth. Levels 4 and 5 stop trying the next byte
before that length. Levels 8 and 9 search to full depth for smaller output.

## Gzip members

Each call to `decodeBlocks` starts at the previous output length. Neither
Huffman loop can copy from an earlier member. The growing form trims the
buffer only once.
