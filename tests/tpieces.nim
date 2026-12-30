## Stream pauses and wrapper counts against whole-buffer decoding.
## Hashing unwritten output, accepting a wrong checksum or succeeding before
## final changed the terminal status. Removing the whole-byte rewind shifted
## the trailer boundary. Counting unread bits as used changed a partial block's
## offset. Bypassing header checks, field completion or final-input handling
## changed the status, as did opening a trailer after failed or raw blocks.
## Ignoring the block pause stalled the call. Omitting short Adler-32
## normalization changed the checksum across a cut.
## removed `if r.state == fsDone` around `r.outcome` (src/nimDeflate/pieces.nim,
## `status`): "empty == Want(state: fsNeedInput)", also with -d:danger.
## typed `consumed` and `written` as int64 (src/nimDeflate/pieces.nim): "32-bit
## counts: ... type mismatch".
## removed `and r.status == isOk` (src/nimDeflate/pieces.nim, `ok`): "a wrong
## checksum is ok".
## omitted `outcome: isTruncated` on the paused `FeedResult`
## (src/nimDeflate/pieces.nim, `feed`): "$ of a paused result holds isOk".
## Setting `used` while a header is read failed: for gzip `headerUsed`, "cut at 1:
## used 1" (src/nimDeflate/pieces.nim, `feedGzipHeader`), and for zlib
## `headerFailures`, "compression method: validated the first header byte alone"
## (`feedZlibField`).
## removed `s.lengths = default(...)` (src/nimDeflate/pieceblocks.nim,
## `readTableCounts`): "zero run over old lengths: got isBadTable, expected isOk".
## A run of zeros one too long (`readRepeat` there) failed "paired cuts: got isBadTable,
## expected isTooLong".

import std/[assertions, os, osproc, sequtils, strutils, typetraits]
import nimDeflate/[adler32, crc32, inflate, pieces]
import utils/[deflatewrite, pieceschedules]

type Want = object ## The fields a call is expected to report.
  state: FeedState
  status: InflateStatus = isTruncated
  consumed, written: int
  used, total: int64

func `==`(a: FeedResult, b: Want): bool =
  a.state == b.state and a.status == b.status and a.consumed == b.consumed and
    a.written == b.written and a.used == b.used and a.total == b.total

proc trailerBoundary() =
  let z = zlibFixed([])
  let blockEnd = z.len - 4
  let suffix = @[0xFE'u8, 0xFF, 0xFD, 0xFC]
  let padded = z & suffix
  var dst: array[258, byte]
  var s = initInflater(dfZlib, dst.len)
  let trailing = s.feed(padded, dst, final = true)
  doAssert trailing.state == fsDone and trailing.status == isTrailing and
    trailing.used == z.len and trailing.consumed == z.len,
    "fast block lookahead shifted the zlib trailer boundary"

  s = initInflater(dfZlib, dst.len)
  let blocks = s.feed(z.toOpenArray(0, blockEnd - 1), dst)
  doAssert blocks == Want(state: fsNeedInput, used: blockEnd, consumed: blockEnd),
    "trailer start did not match the end of the blocks"
  for i in blockEnd ..< z.high:
    let part = s.feed([z[i]], dst)
    doAssert part == Want(state: fsNeedInput, used: blockEnd, consumed: 1),
      "partial checksum changed the block end"

  var late = s
  let verified = s.feed([z[^1]], dst)
  doAssert verified == Want(state: fsNeedInput, used: z.len, consumed: 1),
    "reported isOk before final"
  doAssert s.feed([], dst) == Want(state: fsNeedInput, used: z.len),
    "empty nonfinal call changed the verified end"
  let done = s.feed([], dst, final = true)
  doAssert done == Want(state: fsDone, status: isOk, used: z.len),
    "empty final call did not confirm the trailer"
  doAssert s.feed(suffix, dst) == done, "reopened a finished stream"

  discard late.feed([z[^1]], dst)
  doAssert late.feed(suffix, dst) == Want(
    state: fsDone, status: isTrailing, used: z.len
  ), "suffix arriving after the trailer"

proc okAnswers() =
  let z = zlibFixed([65'u8])
  var dst: array[1, byte]
  var s = initInflater(dfZlib, dst.len)
  let waiting = s.feed(z, dst)
  doAssert waiting.state == fsNeedInput and not waiting.ok, "ok before final"
  doAssert waiting.status == isTruncated, "status before the end"
  doAssert "isOk" notin $waiting, "$ of a paused result holds isOk"
  doAssert s.feed([], dst, final = true).ok, "a verified stream is not ok"
  var bad = z
  bad[^1] = bad[^1] xor 1
  s = initInflater(dfZlib, dst.len)
  let failed = s.feed(bad, dst, final = true)
  doAssert failed.state == fsDone and not failed.ok, "a wrong checksum is ok"

proc defaultResults() =
  # Each way of declaring one, as Nim does not treat them alike.
  proc unassigned(): FeedResult =
    discard

  var
    local: FeedResult
    inArray: array[1, FeedResult]
  for r in [local, inArray[0], unassigned(), default(FeedResult), FeedResult()]:
    doAssert not r.ok, "a default result is ok"
    doAssert r.status == isTruncated, "a default result reads " & $r.status

proc narrowCounts() =
  ## The counts of one call index the caller's buffers where `int` is 32 bits.
  let program = currentSourcePath().parentDir / "utils" / "narrowcounts.nim"
  let (output, code) = execCmdEx(
    quoteShellCommand(
      [
        getCurrentCompilerExe(), "check", "--cpu:i386", "--os:linux", "--hints:off",
        "--warnings:off", program,
      ]
    )
  )
  doAssert code == 0, "32-bit counts: " & output

proc headerFailures() =
  var dst: array[4, byte]
  for (cmf, flg, name) in [
    (0x79'u8, 0x18'u8, "compression method"),
    (0x88'u8, 0x1C'u8, "window size"),
    (0x78'u8, 0x02'u8, "header check bits"),
    (0x78'u8, 0x20'u8, "preset dictionary"),
  ]:
    var s = initInflater(dfZlib, dst.len)
    doAssert s.feed([cmf], dst) == Want(state: fsNeedInput, consumed: 1),
      name & ": validated the first header byte alone"
    doAssert s.feed([flg, 3], dst, final = true) ==
      Want(state: fsDone, status: isBadHeader, consumed: 1),
      name & ": accepted invalid zlib header"
    s = initInflater(dfZlib, dst.len)
    doAssert s.feed([cmf], dst, final = true) ==
      Want(state: fsDone, status: isTruncated, consumed: 1),
      name & ": did not truncate a short header"

proc headerUsed() =
  # A gzip header with every optional field: extra, name, comment and its CRC.
  var gz = @[0x1F'u8, 0x8B, 8, 0x1E, 0, 0, 0, 0, 0, 255, 2, 0, 7, 7, 97, 0, 98, 0]
  let crc = crc32(gz)
  gz.add [byte(crc and 0xFF), byte((crc shr 8) and 0xFF)]
  let gzipHeader = gz.len
  gz.add deflateFixed([65'u8])
  for (format, stream, header) in [
    (dfZlib, zlibFixed([65'u8]), 2), (dfGzip, gz, gzipHeader)
  ]:
    for cut in 0 .. header:
      var dst: array[4, byte]
      var s = initInflater(format, dst.len)
      let want = if cut < header: 0 else: header
      let first = s.feed(stream.toOpenArray(0, cut - 1), dst)
      doAssert first.used == want, $format & " cut at " & $cut & ": used " & $first.used
      # The rest of the header arrives, and nothing after it.
      let whole = s.feed(stream.toOpenArray(cut, header - 1), dst)
      doAssert whole.used == header,
        $format & " header completed at " & $cut & ": used " & $whole.used
    var bad = stream[0 ..< header]
    bad[header - 1] = bad[header - 1] xor 1 # the check bits, or the header CRC
    var dst: array[4, byte]
    var s = initInflater(format, dst.len)
    let refused = s.feed(bad, dst)
    doAssert refused.status == isBadHeader and refused.used == 0,
      $format & " refused header: used " & $refused.used

proc checksumOutput() =
  let z = zlibFixed([65'u8, 65, 65])
  var s = initInflater(dfZlib, int64.high)
  var dst = [0xA5'u8, 0xA5, 0xA5, 0xA5, 0xA5]
  let empty = s.feed([], dst)
  doAssert empty == Want(state: fsNeedInput)
  let r = s.feed(z, dst, final = true)
  doAssert r ==
    Want(
      state: fsDone, status: isOk, consumed: z.len, written: 3, used: z.len, total: 3
    ), "checksum included output beyond written"
  doAssert dst == [65'u8, 65, 65, 0xA5, 0xA5], "wrote beyond reported output"

  var bad = z
  bad[^1] = bad[^1] xor 1
  s = initInflater(dfZlib, dst.len)
  let wrong = s.feed(bad, dst, final = true)
  doAssert wrong ==
    Want(
      state: fsDone,
      status: isBadChecksum,
      consumed: z.len,
      written: 3,
      used: z.len - 4,
      total: 3,
    ), "accepted a wrong trailer checksum"
  s = initInflater(dfZlib, dst.len)
  let short = s.feed(z.toOpenArray(0, z.high - 1), dst, final = true)
  doAssert short ==
    Want(
      state: fsDone,
      status: isNoChecksum,
      consumed: z.len - 1,
      written: 3,
      used: z.len - 4,
      total: 3,
    ), "did not finish a short trailer"

proc checksumCuts() =
  let data = repeat(0xFF'u8, 2 * 5552 + 17)
  let expected = adler32(data)
  for cut in [0, 1, 15, 16, 17, 5551, 5552, 5553, data.len - 15, data.len - 1, data.len]:
    let previous = adler32(data.toOpenArray(0, cut - 1))
    doAssert adler32Update(data.toOpenArray(cut, data.high), previous) == expected,
      "incremental Adler-32 differs at cut " & $cut

proc blockFailures() =
  var
    dst: array[4, byte]
    s = initInflater(dfZlib, 0)
  let short = s.feed([0x78'u8, 0x9C, 1, 2, 0], dst)
  doAssert short == Want(state: fsNeedInput, consumed: 5, used: 3),
    "used included whole unread block bytes"
  doAssert s.feed([], dst, final = true) ==
    Want(state: fsDone, status: isTruncated, used: 3),
    "partial block did not truncate on final"

  s = initInflater(dfZlib, dst.len)
  doAssert s.feed([0x78'u8, 0x9C, 7], dst, final = true) ==
    Want(state: fsDone, status: isBadBlockType, consumed: 3, used: 3),
    "a block error advanced to the zlib trailer"

  var raw: Inflater
  let r = raw.feed(deflateFixed([65'u8]), dst)
  doAssert r.state == fsDone and r.status == isTooLong and r.total == 0,
    "default raw inflater exceeded its zero limit"

proc reusedBuffers(format: DeflateFormat, src: var seq[byte]) =
  var
    s = initInflater(format, 5)
    one: array[1, byte]
    dst: array[4, byte]
  let first = s.feed(src, one)
  doAssert first.state == fsNeedOutput and first.written == 1 and one[0] == 65,
    "first output did not pause the stream"
  for i in 0 ..< first.consumed:
    src[i] = 0xFE
  one[0] = 0xFF
  let last = s.feed(src.toOpenArray(first.consumed, src.high), dst, final = true)
  doAssert last.state == fsDone and last.status == isOk and last.written == 4 and
    dst == [65'u8, 65, 65, 65], "reusing released buffers changed the output"

proc schedules(format: range[dfRaw .. dfZlib]) =
  proc expected(src: openArray[byte], limit: int): Inflated =
    case format
    of dfRaw:
      inflateRaw(src, limit)
    of dfZlib:
      inflate(src, limit)

  proc check(
      src: openArray[byte],
      limit: int,
      want: Inflated,
      cuts: Cuts,
      name: string,
      dst: var seq[byte],
      late = false,
  ) =
    var s = initInflater(format, limit)
    checkSchedule(
      s,
      feed,
      src,
      want,
      cuts,
      $format & " " & name,
      dst,
      late,
      needsFinal = format == dfZlib,
    )

  proc wrap(raw: seq[byte], data: openArray[byte]): seq[byte] =
    case format
    of dfRaw:
      raw
    of dfZlib:
      zlibWrap(raw, data)

  let tiny = [65'u8, 65, 65, 65, 65]
  for raw in [deflateStored(tiny), deflateFixed(tiny), deflateDynamic(tiny)]:
    let src = wrap(raw, tiny)
    everyPair(src, tiny.len, "paired cuts", expected, check)
    everyPair(src & @[0xFE'u8, 0xED], tiny.len, "suffix cuts", expected, check)
  everyPair(wrap(deflateFixed([]), []), 0, "empty stream cuts", expected, check)
  everyPair(wrap(@[7'u8], []), 0, "reserved block cuts", expected, check)
  everyPair(wrap(@[1'u8, 1, 0, 0, 0], []), 0, "bad stored length cuts", expected, check)
  let data = toSeq(0 ..< 380).mapIt((it mod 13 + 65).byte)
  for raw in [deflateStored(data), deflateFixed(data), deflateDynamic(data)]:
    everyCut(wrap(raw, data), data.len, "single cuts", expected, check)
  # The second table skips with runs of zeros over symbols that the first one used.
  let letters = toSeq('a'.byte .. 'z'.byte)
  let digits = toSeq('0'.byte .. '9'.byte)
  var w = BitWriter()
  w.putDynamic(tokenize(letters & letters), false)
  w.putDynamic(tokenize(digits), true)
  let text = letters & letters & digits
  let twoTables = wrap(w.finish(), text)
  doAssert expected(twoTables, text.len).data == text, "two tables: wrong bytes"
  everyCut(twoTables, text.len, "zero run over old lengths", expected, check)
  var reusable = wrap(deflateFixed(tiny), tiny)
  reusedBuffers(format, reusable)

proc main*() =
  static:
    doAssert supportsCopyMem(Inflater) and sizeof(Inflater) <= 48 * 1024
  checksumOutput()
  trailerBoundary()
  okAnswers()
  defaultResults()
  narrowCounts()
  headerFailures()
  headerUsed()
  blockFailures()
  checksumCuts()
  for format in dfRaw .. dfZlib:
    schedules(format)
  echo "Inflater bytes: ", sizeof(Inflater)

when isMainModule:
  main()
