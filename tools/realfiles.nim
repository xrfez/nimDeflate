## `nim realfiles -- FOLDER...`: reads what other programs compressed, every .gz file and the
## image data of every PNG file under the folders, with each reading call. Run it before a
## release: `nim realfiles -- /usr`. Without the `--` Nim finds the task only for a folder in
## this one.
##
## The checksum in a file says whether the first reading gave its writer's bytes. Every other
## reading must give the same and report that many bytes written, and so must the content
## written back at one level, 0 to 9 in turn with each file tried. Each file that is refused
## or read differently is named with the reason. Ends with exit code 1 if there is one, if a
## folder cannot be read, or if no byte was confirmed. Links are not followed.
##
## No file and no content may be larger than 1 GiB, or than a twelfth of the memory that Linux
## says is free at the start when that is less. Other systems are not asked: there a 32-bit
## address space or a container's memory cap can still end the run on a large file. A file over
## this limit is named as not checked, and the last lines count such files; they leave the exit
## code as it is, since their size says nothing about the library. A decoder with a fault that
## runs on until the limit also reads as not checked, with exit code 0: only a file over about
## 1 MiB can state so much content, so look at each file named.

import std/[cmdline, os, strutils]
import nimDeflate

type
  TooLargeError = object of ValueError
    ## The file is over the limit and says nothing else.

  Way = enum ## The calls that read one format.
    growing
    fixed = "Into"
    fed = "feed"

  Reading = object
    status: InflateStatus
    data: seq[byte]
    used: int
    written: int ## the count the call reported, or the size of `data` if it reports none

  Tally = object
    tried: int
    files: int ## those confirmed
    bytes: int64

  Totals = object
    gzips, images: Tally ## what was confirmed
    failures: int
    tooLarge: int ## files not checked

const
  MaxSize {.intdefine: "realfilesMaxSize".} = 1 shl 30
    ## the most bytes of a file and of its content; the test makes it small
  Copies = 12
    ## Checking a file takes up to about 9 times the larger of its size and its content's, as
    ## measured on data that does not compress. The rest is a margin.
  MemInfo {.strdefine: "realfilesMemInfo".} = "/proc/meminfo"
    ## where Linux says how much memory is free; the test gives a file of its own

proc sizeLimit(): int =
  ## The most bytes a file or its content may have, so that checking it does not run out of the
  ## memory Linux reports free. A 32-bit address space or a container's memory cap is not seen,
  ## so a large file can still end the program there; Nim ends it then, and no `except` can
  ## prevent that. A decoder that runs on a fault to the limit is named as not checked, with exit
  ## code 0.
  var limit = MaxSize.int64
  if fileExists(MemInfo):
    for line in lines(MemInfo):
      if line.startsWith("MemAvailable:"):
        let free = line.splitWhitespace[1].parseBiggestInt * 1024
        limit = min(limit, free div Copies)
  result = limit.int

proc imageData(png: string): string =
  ## The contents of the IDAT chunks joined, which are one zlib stream.
  const Signature = "\x89PNG\r\n\x1a\n"
  if not png.startsWith(Signature):
    raise newException(ValueError, "not a PNG file")
  result = ""
  var pos = Signature.len
  while pos + 8 <= png.len:
    var length = 0'i64
    for i in pos ..< pos + 4:
      length = length shl 8 or png[i].ord
    # In a file cut short the last chunk ends with the file.
    let size = min(length, png.len - pos - 8).int
    if png[pos + 4 ..< pos + 8] == "IDAT":
      result.add png[pos + 8 ..< pos + 8 + size]
    pos += size + 12
  if result.len == 0:
    raise newException(ValueError, "a PNG file without image data (IDAT)")

proc feedAll[T: char | byte](
    src: openArray[T], format: DeflateFormat, limit: int
): Reading =
  ## Reads `src` with `feed` in small buffers of odd sizes.
  result = Reading(status: isTruncated)
  var
    inflater = initInflater(format, limit)
    buffer: array[1021, byte]
    pos = 0
    offered = 1
    room = 7
    advanced = true
  while advanced:
    let next = min(pos + offered, src.len)
    let r = inflater.feed(
      src.toOpenArray(pos, next - 1),
      buffer.toOpenArray(0, room - 1),
      final = next == src.len,
    )
    # A wrong count may lie outside the buffer. It is added up as reported.
    result.data.add buffer.toOpenArray(0, clamp(r.written, 0, room) - 1)
    result.written += r.written
    result.status = r.status
    result.used = r.used.int
    pos += r.consumed
    # Before the end each call takes or gives a byte. One that does neither would loop forever.
    advanced = r.state != fsDone and r.consumed + r.written > 0
    offered = 509
    room = buffer.len

proc read[T: char | byte](
    src: openArray[T], format: DeflateFormat, way: Way, size: int
): Reading =
  ## Reads `src`. `size` is the output's exact size for `fixed`, and its limit otherwise.
  case way
  of growing:
    let r =
      case format
      of dfRaw:
        inflateRaw(src, size)
      of dfZlib:
        inflate(src, size)
      of dfGzip:
        gunzip(src, size)
    result = Reading(status: r.status, data: r.data, used: r.used, written: r.data.len)
  of fixed:
    result = Reading(data: newSeq[byte](size))
    let r =
      case format
      of dfRaw:
        inflateRawInto(src, result.data)
      of dfZlib:
        inflateInto(src, result.data)
      of dfGzip:
        gunzipInto(src, result.data)
    result.status = r.status
    result.used = r.used
    result.written = r.written
  of fed:
    result = feedAll(src, format, size)

proc confirmWhole(got: Reading, size: int, label: string) =
  ## Raises `ValueError` unless `got` is a verified reading of all `size` bytes of input.
  if got.status != isOk or got.used != size:
    let reason = $got.status & " (" & got.status.describe & "), "
    raise newException(
      ValueError, label & ": " & reason & $got.used & " of " & $size & " bytes used"
    )

proc confirmSame[T: char | byte](
    src: openArray[T], format: DeflateFormat, want: seq[byte], label: string
) =
  ## Raises `ValueError` unless each way to read `src` gives `want`.
  for way in Way:
    let name = label & ", " & $format & " " & $way
    let got = read(src, format, way, want.len)
    got.confirmWhole(src.len, name)
    if got.written != want.len:
      raise newException(
        ValueError, name & ": " & $got.written & " of " & $want.len & " bytes written"
      )
    if got.data != want:
      raise newException(ValueError, name & ": other bytes")

proc confirm(
    stream: string, format: DeflateFormat, level: range[0 .. 9], limit: int
): int =
  ## Checks one stream with every reader, and its content with every writer at `level`.
  ## Returns the size of the content. Raises `ValueError` with the reason at a difference,
  ## and `TooLargeError` when the content has more than `limit` bytes.
  let whole = read(stream, format, growing, limit)
  # Any other size with this status is a fault of the library.
  if whole.status == isTooLong and whole.data.len == limit:
    raise newException(TooLargeError, "the content is over " & $limit & " bytes")
  whole.confirmWhole(stream.len, "refused")
  confirmSame(stream, format, whole.data, "read")
  if format == dfZlib:
    # Between the 2 bytes of header and the 4 of checksum lies a raw stream.
    confirmSame(stream.toOpenArray(2, stream.high - 4), dfRaw, whole.data, "read")
  for target in DeflateFormat:
    let packed =
      case target
      of dfRaw:
        deflateRaw(whole.data, level)
      of dfZlib:
        deflate(whole.data, level)
      of dfGzip:
        gzip(whole.data, level)
    confirmSame(packed, target, whole.data, "written at level " & $level)
  result = whole.data.len

proc fail(totals: var Totals, path, reason: string) =
  inc totals.failures
  # The lines after the first of a system error repeat the path.
  echo path, ": ", reason.splitLines[0]

proc check(tally: var Tally, path: string, format: DeflateFormat, limit: int) =
  ## Checks the file `path`, a PNG file for `dfZlib`, and counts it once it is confirmed.
  let level = tally.tried mod 10
  inc tally.tried
  if getFileSize(path) > limit:
    raise newException(TooLargeError, "the file is over " & $limit & " bytes")
  var stream = readFile(path)
  if format == dfZlib:
    stream = imageData(stream)
  tally.bytes += confirm(stream, format, level, limit)
  inc tally.files

proc checkFile(totals: var Totals, path: string, limit: int) =
  ## Checks `path` if its name ends in .gz or .png, in either case.
  try:
    case path.splitFile.ext.toLowerAscii
    of ".gz":
      totals.gzips.check(path, dfGzip, limit)
    of ".png":
      totals.images.check(path, dfZlib, limit)
    else:
      discard
  except TooLargeError as e:
    inc totals.tooLarge
    echo path, ": not checked: ", e.msg
  except CatchableError, Defect:
    # A defect here is a fault of the library, and the file that shows it is to be named.
    totals.fail(path, getCurrentExceptionMsg())

proc checkFolder(totals: var Totals, folder: string, limit: int) =
  try:
    # `walkDirRec` would pass over a folder inside that it cannot open.
    for kind, path in walkDir(folder, checkDir = true, skipSpecial = true):
      case kind
      of pcFile:
        totals.checkFile(path, limit)
      of pcDir:
        totals.checkFolder(path, limit)
      of pcLinkToFile, pcLinkToDir:
        discard
  except OSError as e:
    totals.fail(folder, e.msg)

proc main() =
  let limit = sizeLimit()
  var totals = Totals()
  for folder in commandLineParams():
    if symlinkExists(folder):
      totals.fail(folder, "a link, which is not followed")
    else:
      totals.checkFolder(folder, limit)
  echo ".gz files confirmed: ", totals.gzips.files, ", ", totals.gzips.bytes, " bytes"
  echo "PNG files confirmed: ", totals.images.files, ", ", totals.images.bytes, " bytes"
  if totals.tooLarge > 0:
    echo "not checked, too large: ", totals.tooLarge, ", named above"
  if totals.failures > 0:
    echo "failed: ", totals.failures, ", named above"
  if totals.gzips.bytes + totals.images.bytes == 0:
    echo "no byte was confirmed (usage: nim realfiles -- FOLDER...)"
    quit QuitFailure
  elif totals.failures > 0:
    quit QuitFailure

when isMainModule:
  main()
