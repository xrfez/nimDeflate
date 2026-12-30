## What compressing gives in a `const`, against what it gives at run time.
##
## Seen to fail:
## Comparing eight bytes at a time with `copyMem` in a `const` too did not compile on Nim
## 2.2.0: "cannot 'importc' variable at compile time; c_memcpy".
## Storing 16-bit positions one too high in a `const` failed "pieces give the whole-buffer
## stream, dfRaw, level 1", and "16-bit positions in a const" where that check does not run.
## Taking 8 bytes less room for a block did not compile in a `const`.

import std/[assertions, sequtils]
import nimDeflate
import utils/[bytefixtures, deflatecheck]

proc fastStreams[B: char | byte](
    src: openArray[B]
): array[1 .. 3, array[3, seq[byte]]] =
  for level in 1 .. 3:
    let raw = deflateRaw(src, level)
    let wrapped = deflate(src, level)
    let member = gzip(src, level)
    block:
      checkAppends(addDeflateRaw, raw, src, level)
    block:
      checkAppends(addDeflate, wrapped, src, level)
    block:
      checkAppends(addGzip, member, src, level)
    when (NimMajor, NimMinor) >= (2, 4):
      for (format, packed) in [(dfRaw, raw), (dfZlib, wrapped), (dfGzip, member)]:
        var s = initDeflater(format, level)
        var dst: array[64, byte]
        let first = s.feed(src.toOpenArray(0, 4), dst)
        var streamed = @(dst.toOpenArray(0, first.written - 1))
        let last = s.feed(src.toOpenArray(5, src.high), dst, final = true)
        streamed.add dst.toOpenArray(0, last.written - 1)
        doAssert last.state == fsDone and streamed == packed,
          "pieces give the whole-buffer stream, " & $format & ", level " & $level
    result[level] = [raw, wrapped, member]

const
  FastText = "x12341234123"
  FastStreamsInConst = fastStreams(FastText)
  FastByteStreamsInConst = fastStreams(FastText.toOpenArrayByte(0, FastText.high))

proc steppedStreams(): array[1 .. 3, seq[byte]] =
  # The repeat of eight bytes and more runs in a `const` from Nim 2.4 on, as below.
  let front = uniqueTriples(700)
  for level in 1 .. 3:
    result[level] = deflateRaw(front & front[50 ..< 90], level)

func everyForm[D: string | seq[byte]](text: string): D =
  # A stored block, and one with codes of its own and matches of eight bytes and more.
  result = default(D)
  {.cast(noSideEffect).}:
    result.addDeflateRaw(text, 0)
    result.addDeflateRaw(text, 6)

const
  FormsText =
    "It was the best of times, it was the worst of times, it was the age of " &
    "wisdom, it was the age of foolishness, it was the epoch of belief, it was the " &
    "epoch of incredulity, it was the season of Light, it was the season of Darkness"
  FormsInConst = everyForm[string](FormsText)
  ByteFormsInConst = everyForm[seq[byte]](FormsText)

when (NimMajor, NimMinor) >= (2, 4):
  const SteppedStreamsInConst = steppedStreams()

static:
  doAssert FastByteStreamsInConst == FastStreamsInConst,
    "fast writers with bytes in a const"

proc main() =
  var text = FastText
  doAssert fastStreams(text) == FastStreamsInConst, "fast writers in a const"
  doAssert fastStreams(text.toOpenArrayByte(0, text.high)) == FastStreamsInConst,
    "fast writers with bytes and text"
  for level in 1 .. 3:
    doAssert streamWith[int32](FastText.mapIt(byte(it)), level) ==
      FastStreamsInConst[level][0], "16-bit positions in a const"
  when (NimMajor, NimMinor) >= (2, 4):
    doAssert steppedStreams() == SteppedStreamsInConst, "steps over noise in a const"
  let forms = everyForm[seq[byte]](FormsText)
  doAssert (forms[FormsText.len + 5] and 6) == 4, "the second block has its own codes"
  doAssert ByteFormsInConst == forms, "stored and dynamic blocks in a const"
  doAssert FormsInConst == everyForm[string](FormsText), "the same as text"

when isMainModule:
  main()
