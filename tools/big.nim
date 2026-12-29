## `nim big`: sends 4.5 GiB of made-up data in each format through a `Deflater` at level 1
## straight into an `Inflater`, with buffers of 64 KiB. Run it before a release: the counts
## pass 2^32 only with this much data. `nim big -- 512` takes 512 MiB instead, for a short try
## in which no count gets that far. A count that is not a positive whole number, or that does
## not fit, prints the usage line.
##
## The data is made as it goes and never held whole. Raw Deflate gets random bytes, which do
## not pack, so the packed stream passes 2^32 too, and with it every count of both sides. zlib
## and gzip get data that packs to less than half its size, so that dynamic blocks are tried;
## their packed stream stays under 2^32.
##
## The three formats run side by side, and each prints one line at its end. A format fails when
## what comes out has another CRC-32 than what went in, when a count of bytes is wrong on
## either side, when `consumed` or `written` is not what that call was offered, when packed
## or plain bytes are left over, when a status is not `isOk`, or when the size field of gzip
## is not the length modulo 2^32. Each failure is named, and the exit code is then 1.

import std/[cmdline, monotimes, strutils, times]
import nimDeflate

const
  BufferSize = 64 * 1024
  DefaultMiB = 4608 ## 4.5 GiB
  BytesPerMiB = 1024'i64 * 1024

type
  Source = object ## The made-up data, picked by xorshift64.
    state: uint64
    anyByte: bool ## random bytes, not only the letters from `a` to `h`
    left: int64 ## bytes still to make
    crc: uint32 ## of the bytes made

  Sink = object ## What comes out of the `Inflater`, which is checked and dropped.
    inflater: Inflater
    buffer: seq[byte]
    last: FeedResult
    packed: int64 ## packed bytes offered
    tail: uint32 ## the last 4 of them, little-endian: the size field of gzip
    bytes: int64 ## bytes that came out
    crc: uint32 ## of those

  Job = object
    format: DeflateFormat
    size: int64
    failed: ptr bool

proc fill(source: var Source, buffer: var seq[byte]) =
  ## Makes the next bytes, as many as `BufferSize` or all that are left.
  let size = min(source.left, BufferSize).int
  buffer.setLen(size)
  var pos = 0
  while pos < size:
    var x = source.state
    x = x xor (x shl 13)
    x = x xor (x shr 7)
    x = x xor (x shl 17)
    source.state = x
    var bytes = x
    if not source.anyByte:
      # 3 random bits in each of 8 bytes, on top of `a`.
      bytes = (x and 0x0707070707070707'u64) + 0x6161616161616161'u64
    copyMem(addr buffer[pos], addr bytes, min(8, size - pos))
    pos += 8
  source.left -= size
  source.crc = crc32(buffer, source.crc)

proc confirm(what: string, got, want: int64) =
  if got != want:
    raise newException(ValueError, what & " is " & $got & ", not " & $want)

proc confirmCall(side: string, got: FeedResult, offeredIn, offeredOut: int) =
  ## A call's counts stay within what it was offered, and a pause uses that side up.
  ## `used` is counted apart, so a short `consumed` would otherwise pass.
  if got.consumed notin 0 .. offeredIn:
    raise newException(
      ValueError,
      "consumed of the " & side & " is " & $got.consumed & ", not within the " &
        $offeredIn & " offered",
    )
  if got.written notin 0 .. offeredOut:
    raise newException(
      ValueError,
      "written of the " & side & " is " & $got.written & ", not within the " &
        $offeredOut & " offered",
    )
  if got.state == fsNeedInput and got.consumed != offeredIn:
    raise newException(
      ValueError,
      "consumed of the " & side & " is " & $got.consumed & ", not the " & $offeredIn &
        " offered",
    )
  if got.state == fsNeedOutput and got.written != offeredOut:
    raise newException(
      ValueError,
      "written of the " & side & " is " & $got.written & ", not the " & $offeredOut &
        " offered",
    )

proc confirmUsed(what: string, left, total: int) =
  if left != 0:
    raise newException(ValueError, what & " left " & $left & " of " & $total & " bytes")

proc take(sink: var Sink, packed: openArray[byte], final: bool) =
  ## Decodes the next part of the packed stream. All of `packed` is used unless the
  ## `Inflater` fails: `used` is counted apart from `consumed`.
  for i in max(0, packed.len - 4) ..< packed.len:
    sink.tail = sink.tail shr 8 or packed[i].uint32 shl 24
  sink.packed += packed.len
  var
    pos = 0
    more = true
  while more:
    let offered = packed.len - pos
    sink.last = sink.inflater.feed(
      packed.toOpenArray(pos, packed.high), sink.buffer, final = final
    )
    confirmCall("Inflater", sink.last, offered, sink.buffer.len)
    pos += sink.last.consumed
    sink.bytes += sink.last.written
    sink.crc =
      crc32(sink.buffer.toOpenArray(0, sink.last.written - 1), previous = sink.crc)
    # A call that neither takes nor gives a byte would be repeated forever.
    more =
      sink.last.state == fsNeedOutput and sink.last.consumed + sink.last.written > 0
  if not (sink.last.state == fsDone and sink.last.status != isOk):
    confirmUsed("take", packed.len - pos, packed.len)

proc confirmRun(
    format: DeflateFormat, size: int64, source: Source, packer: FeedResult, sink: Sink
) =
  ## Raises `ValueError` with the first thing that is wrong at the end of a run.
  if packer.state != fsDone or packer.status != isOk:
    raise newException(
      ValueError, "the Deflater ends with " & $packer.state & ", " & $packer.status
    )
  if sink.last.state != fsDone or sink.last.status != isOk:
    raise newException(
      ValueError,
      "the Inflater ends with " & $sink.last.state & ", " & $sink.last.status & " after " &
        $sink.bytes & " bytes",
    )
  confirm("the count of bytes out", sink.bytes, size)
  confirm("the CRC-32 of the bytes out", sink.crc.int64, source.crc.int64)
  confirm("used of the Deflater", packer.used, size)
  confirm("total of the Deflater", packer.total, sink.packed)
  confirm("used of the Inflater", sink.last.used, sink.packed)
  confirm("total of the Inflater", sink.last.total, size)
  if format == dfGzip:
    confirm("the size field of gzip", sink.tail.int64, size and 0xffff_ffff'i64)

proc run(format: DeflateFormat, size: int64): int64 =
  ## Sends `size` bytes through both sides and returns the size of the packed stream.
  ## Raises `ValueError` at a failure.
  var
    source = Source(state: 0x9e3779b97f4a7c15'u64, anyByte: format == dfRaw, left: size)
    deflater = initDeflater(format, level = 1)
    sink = Sink(inflater: initInflater(format, size), buffer: newSeq[byte](BufferSize))
    plain = newSeqOfCap[byte](BufferSize)
    packed = newSeq[byte](BufferSize)
    pos = 0
    last: FeedResult
    more = true
  while more:
    if pos == plain.len:
      source.fill(plain)
      pos = 0
    let offered = plain.len - pos
    last = deflater.feed(
      plain.toOpenArray(pos, plain.high), packed, final = source.left == 0
    )
    confirmCall("Deflater", last, offered, packed.len)
    pos += last.consumed
    sink.take(packed.toOpenArray(0, last.written - 1), final = last.state == fsDone)
    more = last.state != fsDone and last.consumed + last.written > 0
  if last.state == fsDone:
    confirmUsed("the Deflater", plain.len - pos, plain.len)
  confirmRun(format, size, source, last, sink)
  result = sink.packed

proc report(job: Job) {.thread.} =
  let
    name = ($job.format)[2 ..^ 1].toLowerAscii
    start = getMonoTime()
  try:
    let packed = run(job.format, job.size)
    let seconds = (getMonoTime() - start).inMilliseconds.float / 1000
    echo name,
      ": ",
      job.size,
      " bytes in, ",
      packed,
      " packed, ",
      formatFloat(seconds, ffDecimal, 1),
      " s"
  except ValueError as e:
    echo name, ": failed: ", e.msg
    job.failed[] = true

proc main() =
  var mib = DefaultMiB
  try:
    if paramCount() > 0:
      mib = parseInt(paramStr(1))
  except ValueError:
    mib = 0
  let fits = mib > 0 and mib.int64 <= high(int64) div BytesPerMiB
  if not fits or paramCount() > 1:
    quit "usage: nim big [-- MiB]"
  let size = mib.int64 * BytesPerMiB
  var
    threads: array[DeflateFormat, Thread[Job]]
    failed: array[DeflateFormat, bool]
  for format in DeflateFormat:
    let job = Job(format: format, size: size, failed: addr failed[format])
    createThread(threads[format], report, job)
  joinThreads(threads)
  if true in failed:
    quit QuitFailure

when isMainModule:
  main()
