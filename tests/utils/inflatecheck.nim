## What the tests of the inflate reader share: the header of a hand-made dynamic block and
## the comparison of the decoder with `inflateref` on one input. Under `nim asan` an import
## also checks that the sanitizer's define is there: with it taken out of task asan
## (config.nims), `nim asan` stops at compile time.

import std/[assertions, compilesettings, strutils]
import nimDeflate/inflate
import deflatewrite, inflateprobe
from inflateref import nil

static:
  # without the define, `nim asan` passes and can miss a read of an unset table entry
  doAssert defined(nimDeflateSanitize) or
    "-fsanitize=address" notin querySetting(commandLine),
    "put -d:nimDeflateSanitize back into the flags of task asan (config.nims)"

const Guard* = 64
  ## 64 bytes stand after the output buffer. A write into them shows a decoder that
  ## wrote past its end.

proc dynamicHeader*(w: var BitWriter, litLens, distLens: openArray[int], final = true) =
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

proc filled(size, seed: int, guard: int): seq[byte] =
  ## `newSeq` allocates exactly `size + guard` bytes (no spare capacity), so that the
  ## address sanitizer sees a read or write one byte past it when `guard` is 0.
  result = newSeq[byte](size + guard)
  for i in 0 ..< result.len:
    result[i] = byte((i * 131 + seed) and 0xFF)

proc sameResults*(z: openArray[byte], size, seed: int, raw: bool): InflateStatus =
  ## Both decoders on `z` into buffers of `size` (a third of the time with `Guard`
  ## bytes behind them, otherwise exactly `size`), the same pattern in each:
  ## everything must come out equal. The input is copied to
  ## exactly its length: `nim asan` then sees a read past it.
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
