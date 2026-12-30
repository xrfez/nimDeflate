import std/[monotimes, os, osproc, streams, strformat, strutils, tempfiles, times]
import nimDeflate
import ./zlibbench

when defined(zippy):
  import zippy

type
  Operation {.pure.} = enum
    Into = "inflateInto"
    Limited = "inflate"
    Level1 = "deflate-1"
    Level6 = "deflate-6"
    Level9 = "deflate-9"
    Gunzip = "gunzip"
    GunzipInto = "gunzipInto"
    Gzip = "gzip"
    InflateLarge = "inflate 64K"
    InflateSmall = "inflate 4K"
    Pieces1Large = "pieces-1"
    Pieces1Small = "pieces-1 4K"
    Pieces6Large = "pieces-6"
    Pieces6Small = "pieces-6 4K"

  PieceOperation = range[Pieces1Large .. Pieces6Small]
  Sample = tuple[ns: int64, bytes: int]
  Timings = object
    ours, baseline: Sample
    when defined(zippy):
      other: Sample

  Batch = object
    raw, encoded, members: seq[string] # members: each record as a gzip file
    buffer, pieceBuffer: seq[byte]

const
  Levels: array[Operation, range[0 .. 9]] = [0, 0, 1, 6, 9, 0, 0, 6, 0, 0, 1, 1, 6, 6]
  LargeBuffer = 65536
  SmallBuffer = 4096
  # The size of the input and of the output buffer.
  PieceSizes: array[PieceOperation, int] =
    [LargeBuffer, SmallBuffer, LargeBuffer, SmallBuffer]
  # `deflate` at a level and the same in pieces, for one set of rows each.
  PieceGroups =
    [[Level1, Pieces1Large, Pieces1Small], [Level6, Pieces6Large, Pieces6Small]]
  DecodePieces = {InflateLarge, InflateSmall}
  DecodeSizes: array[InflateLarge .. InflateSmall, int] = [LargeBuffer, SmallBuffer]
  GzipOps = {Gunzip, GunzipInto, Gzip}
  ReuseBuffer = {Into, GunzipInto} + DecodePieces
  Rounds = 10
  BenchDir = currentSourcePath.parentDir

proc zlibInput(batch: var Batch, op: Operation): ptr seq[string] =
  if Levels[op] != 0:
    result = addr batch.raw
  elif op in GzipOps:
    result = addr batch.members
  else:
    result = addr batch.encoded

proc runZlib(batch: var Batch, z: var ZlibRow, op: Operation, context: string): int =
  let records = batch.zlibInput(op)
  if op in DecodePieces:
    let size = DecodeSizes[op]
    for i in 0 ..< records[].len:
      for piece in z.zlibPieces(
        records[][i], batch.pieceBuffer.toOpenArray(0, size - 1), context, i
      ):
        result += piece.written(size)
  else:
    for i in 0 ..< records[].len:
      if op in ReuseBuffer:
        result += z.zlibRecord(records[][i], batch.buffer, context, i)
      else:
        var output = newSeqUninit[byte](z.capacity)
        result += z.zlibRecord(records[][i], output, context, i)

proc load(path: string): seq[string] =
  let stream = openFileStream(path, fmRead)
  defer:
    stream.close()
  for line in stream.lines:
    result.add stream.readStr(line.parseInt)

proc loadBatch(dir: string): Batch =
  result = Batch(
    raw: load(dir / "raw"), encoded: load(dir / "zlib"), members: load(dir / "gzip")
  )
  result.buffer = newSeq[byte](result.raw[0].len)
  result.pieceBuffer = newSeqUninit[byte](LargeBuffer)

template bytesOf(s: string): untyped =
  s.toOpenArrayByte(0, s.high)

iterator packedPieces(
    record: string, op: PieceOperation, output: var openArray[byte]
): int =
  ## Compresses `record` as `deflate` does, through `output`. Gives the number of bytes
  ## put there, which the next step overwrites.
  var
    s = initDeflater(dfZlib, Levels[op])
    first = 0
    state = fsNeedInput
  while state != fsDone:
    let stop = min(first + PieceSizes[op], record.len)
    let r = s.feed(
      record.toOpenArrayByte(first, stop - 1), output, final = stop == record.len
    )
    first += r.consumed
    state = r.state
    yield r.written

iterator inflatedPieces(
    record: string, limit: int, output: var openArray[byte]
): FeedResult =
  var
    s = initInflater(dfZlib, limit.int64)
    first, stop: int
  while true:
    if first == stop:
      stop = min(first + output.len, record.len)
    let r = s.feed(
      record.toOpenArrayByte(first, stop - 1), output, final = stop == record.len
    )
    first += r.consumed
    yield r
    if r.state == fsDone:
      break

proc run(batch: var Batch, op: Operation): int =
  case op
  of Into:
    for record in batch.encoded:
      let decoded = inflateInto(bytesOf(record), batch.buffer)
      doAssert decoded.status == isOk, $decoded.status
      result += decoded.written
  of Limited:
    for record in batch.encoded:
      let decoded = inflate(bytesOf(record), limit = batch.buffer.len)
      doAssert decoded.status == isOk, $decoded.status
      result += decoded.data.len
  of Level1, Level6, Level9:
    for record in batch.raw:
      result += deflate(bytesOf(record), Levels[op]).len
  of GunzipInto:
    for record in batch.members:
      let decoded = gunzipInto(bytesOf(record), batch.buffer)
      doAssert decoded.status == isOk, $decoded.status
      result += decoded.written
  of Gunzip:
    for record in batch.members:
      let decoded = gunzip(bytesOf(record), limit = batch.buffer.len)
      doAssert decoded.status == isOk, $decoded.status
      result += decoded.data.len
  of Gzip:
    for record in batch.raw:
      result += gzip(bytesOf(record), Levels[op]).len
  of InflateLarge, InflateSmall:
    let size = DecodeSizes[op]
    for record in batch.encoded:
      for piece in inflatedPieces(
        record, batch.buffer.len, batch.pieceBuffer.toOpenArray(0, size - 1)
      ):
        result += piece.written
  of Pieces1Large .. Pieces6Small:
    var output = newSeq[byte](PieceSizes[op])
    for record in batch.raw:
      for written in packedPieces(record, op, output):
        result += written

when defined(zippy):
  proc zippyFormat(op: Operation): CompressedDataFormat =
    if op in GzipOps: dfGzip else: dfZlib

  proc runZippy(batch: Batch, op: Operation): int =
    let format = zippyFormat(op)
    if Levels[op] == 0:
      let records = if op in GzipOps: batch.members else: batch.encoded
      for record in records:
        result += uncompress(record, format).len
    else:
      for record in batch.raw:
        result += compress(record, Levels[op], format).len

proc toText(bytes: openArray[byte]): string =
  result = newString(bytes.len)
  for i, b in bytes:
    result[i] = char(b)

proc deflated(raw: seq[string], level: range[0 .. 9]): seq[string] =
  for record in raw:
    result.add toText(deflate(bytesOf(record), level))

proc gzipped(raw: seq[string], level: range[0 .. 9]): seq[string] =
  for record in raw:
    result.add toText(gzip(bytesOf(record), level))

proc deflatedInPieces(raw: seq[string], op: PieceOperation): seq[string] =
  var output = newSeq[byte](PieceSizes[op])
  for record in raw:
    var packed = ""
    for written in packedPieces(record, op, output):
      packed.add toText(output.toOpenArray(0, written - 1))
    result.add packed

proc verifyStatus(
    output: Inflated | InflateResult | FeedResult, context: string, i: int
) =
  if output.status != isOk:
    raise newException(CheckError, &"{context}: record {i} returned {output.status}")

proc checkedDecode(
    record: string, limit: int, op: Operation, context: string, i: int
): string =
  let output =
    if op in GzipOps:
      gunzip(bytesOf(record), limit)
    else:
      inflate(bytesOf(record), limit)
  verifyStatus(output, context, i)
  result = toText(output.data)

proc decoded(packed, raw: seq[string], op: Operation, context: string): seq[string] =
  for i, record in packed:
    result.add checkedDecode(record, raw[i].len, op, context, i)

proc nimOutput(batch: var Batch, op: Operation, context: string): seq[string] =
  case op
  of Into, GunzipInto:
    let records = if op == Into: batch.encoded else: batch.members
    for i, record in records:
      let output =
        if op == Into:
          inflateInto(bytesOf(record), batch.buffer)
        else:
          gunzipInto(bytesOf(record), batch.buffer)
      verifyStatus(output, context, i)
      result.add toText(batch.buffer.toOpenArray(0, output.written - 1))
  of Limited, Gunzip:
    let records = if op == Limited: batch.encoded else: batch.members
    for i, record in records:
      result.add checkedDecode(record, batch.buffer.len, op, context, i)
  of Level1, Level6, Level9:
    result = decoded(deflated(batch.raw, Levels[op]), batch.raw, op, context)
  of Gzip:
    result = decoded(gzipped(batch.raw, Levels[op]), batch.raw, op, context)
  of InflateLarge, InflateSmall:
    let size = DecodeSizes[op]
    for i, record in batch.encoded:
      var text = newStringOfCap(batch.raw[i].len)
      var done: FeedResult
      for piece in inflatedPieces(
        record, batch.buffer.len, batch.pieceBuffer.toOpenArray(0, size - 1)
      ):
        done = piece
        text.add toText(batch.pieceBuffer.toOpenArray(0, piece.written - 1))
      verifyStatus(done, context, i)
      result.add text
  of Pieces1Large .. Pieces6Small:
    result = decoded(deflatedInPieces(batch.raw, op), batch.raw, op, context)

proc zlibOutput(
    batch: var Batch, z: var ZlibRow, op: Operation, context: string
): seq[string] =
  let records = batch.zlibInput(op)
  if op in DecodePieces:
    let size = DecodeSizes[op]
    for i, record in records[]:
      var text = newStringOfCap(batch.raw[i].len)
      for piece in z.zlibPieces(
        record, batch.pieceBuffer.toOpenArray(0, size - 1), context, i
      ):
        text.add toText(batch.pieceBuffer.toOpenArray(0, piece.written(size) - 1))
      result.add text
  else:
    var output = newSeqUninit[byte](z.capacity)
    for i in 0 ..< records[].len:
      let written = z.zlibRecord(records[][i], output, context, i)
      result.add toText(output.toOpenArray(0, written - 1))
    if Levels[op] != 0:
      result = decoded(result, batch.raw, op, context)

when defined(zippy):
  proc zippyOutput(batch: Batch, op: Operation, context: string): seq[string] =
    let format = zippyFormat(op)
    if Levels[op] == 0:
      let records = if op in GzipOps: batch.members else: batch.encoded
      for record in records:
        result.add uncompress(record, format)
    else:
      var packed: seq[string]
      for record in batch.raw:
        packed.add compress(record, Levels[op], format)
      result = decoded(packed, batch.raw, op, context)

proc verify(context: string, got, want: seq[string], wanted = "the original") =
  # Stops at the first record that differs from what is wanted, naming row and side.
  if got.len != want.len:
    raise newException(CheckError, &"{context}: {got.len} records, expected {want.len}")
  for i in 0 ..< want.len:
    if got[i] != want[i]:
      raise newException(CheckError, &"{context}: record {i} differs from {wanted}")

proc verifyRow(batch: var Batch, z: var ZlibRow, name: string, op: Operation) =
  ## Before timing, compares every side's output with the original records.
  ## Changing a byte in a piece on either side fails here.
  let row = &"check failed: {name} {$op}"
  let nimCheck = row & ", Nim side"
  let zlibCheck = row & ", zlib side"
  verify(nimCheck, nimOutput(batch, op, nimCheck), batch.raw)
  verify(zlibCheck, zlibOutput(batch, z, op, zlibCheck), batch.raw)
  when defined(zippy):
    if op notin DecodePieces:
      let zippyCheck = row & ", zippy side"
      verify(zippyCheck, zippyOutput(batch, op, zippyCheck), batch.raw)

template sample(body: untyped): Sample =
  let start = getMonoTime()
  let bytes = body
  ((getMonoTime() - start).inNanoseconds, bytes)

proc keepBest(best: var Sample, reading: Sample) =
  if reading.ns < best.ns:
    best = reading

proc instructions(valgrind, dir: string, op: Operation, side = "nim"): int64 =
  let report = dir / "cachegrind"
  var counts: array[2, int64]
  for reps in 0 .. 1:
    let cmd = quoteShellCommand(
      [
        valgrind,
        "--tool=cachegrind",
        "--cache-sim=no",
        "--cachegrind-out-file=" & report,
        getAppFilename(),
        "--worker",
        dir,
        $op,
        $reps,
        side,
      ]
    )
    let (output, code) = execCmdEx(cmd)
    if code != 0:
      quit output
    for line in lines(report):
      if line.startsWith("summary: "):
        counts[reps] = parseBiggestInt(line.substr(9).strip())
  result = counts[1] - counts[0]

proc instructionColumns(valgrind, dir, name: string, op: Operation): string =
  ## A copy of a compressed record in the zlib loop crosses the reused-buffer limit.
  let
    nimIr = instructions(valgrind, dir, op)
    zlibIr = instructions(valgrind, dir, op, "zlib")
    glueIr = instructions(valgrind, dir, op, "glue")
    outside = 100 * glueIr / zlibIr
    limit = if op in ReuseBuffer: 1 else: 2
  if outside > limit.float:
    raise newException(
      CheckError,
      &"check failed: {name} {$op}, outside zlib: {outside:.3f}% exceeds {limit}%",
    )
  result = &" {nimIr:>14} {zlibIr:>14} {nimIr / zlibIr:>7.3f} {outside:>9.3f}"

proc meetsBar(op: Operation, tiny: bool, timeRatio, sizeRatio: float): bool =
  if Levels[op] == 0:
    result = timeRatio <= (if tiny: 1.0 else: 1.2)
  else:
    result = timeRatio <= 1.5 and sizeRatio <= 1.005

proc timings(
    batch: var Batch, z: var ZlibRow, op: Operation, context: string
): Timings =
  result = Timings(ours: (int64.high, 0), baseline: (int64.high, 0))
  when defined(zippy):
    result.other = (int64.high, 0)
  for round in 0 .. Rounds:
    # Reverse order each round and discard the first round as warmup.
    var
      nimResult: Sample
      zlibResult: Sample
    when defined(zippy):
      var zippyResult: Sample
    if round mod 2 == 0:
      nimResult = sample(batch.run(op))
      zlibResult = sample(batch.runZlib(z, op, context))
      when defined(zippy):
        if op notin DecodePieces:
          zippyResult = sample(batch.runZippy(op))
    else:
      when defined(zippy):
        if op notin DecodePieces:
          zippyResult = sample(batch.runZippy(op))
      zlibResult = sample(batch.runZlib(z, op, context))
      nimResult = sample(batch.run(op))
    if round > 0:
      result.ours.keepBest(nimResult)
      result.baseline.keepBest(zlibResult)
      when defined(zippy):
        if op notin DecodePieces:
          result.other.keepBest(zippyResult)

proc row(
    batch: var Batch, dir, name, valgrind: string, op: Operation, wholeNs: var int64
): bool =
  let context = &"check failed: {name} {$op}, zlib side"
  var z: ZlibRow
  z.initZlib(Levels[op], op in GzipOps, batch.buffer.len, context)
  defer:
    z.close()
  verifyRow(batch, z, name, op)
  let
    best = batch.timings(z, op, context)
    ours = best.ours
    baseline = best.baseline
  if op == Limited:
    wholeNs = ours.ns
  let
    comp = Levels[op] != 0
    timeRatio = ours.ns / baseline.ns
    sizeRatio = ours.bytes / baseline.bytes
    size =
      if comp:
        &"{ours.bytes:>8}/{baseline.bytes:<8} {sizeRatio:>7.3f}"
      else:
        " ".repeat(25)
    wholeRatio =
      if op in DecodePieces:
        ours.ns / wholeNs
      else:
        0.0
    limit = if name == "noise": 1.5 else: 1.2
    met =
      case op
      of InflateLarge:
        wholeRatio <= limit
      of InflateSmall:
        true
      else:
        meetsBar(op, name == "tiny", timeRatio, sizeRatio)
    mark =
      if op == InflateSmall:
        "none"
      elif met:
        "met"
      else:
        "missed"
  var line =
    &"{name:<7} {$op:<11} {ours.ns.float / 1e6:>9.3f} " &
    &"{baseline.ns.float / 1e6:>9.3f} {timeRatio:>7.3f} {size} {mark:<6}"
  when defined(zippy):
    if op in DecodePieces:
      line.add " ".repeat(21)
    else:
      line.add &" {best.other.ns.float / 1e6:>9.3f}"
      if comp:
        line.add &" {best.other.bytes:>10}"
      else:
        line.add " ".repeat(11)
  if valgrind.len != 0:
    line.add instructionColumns(valgrind, dir, name, op)
  if op in DecodePieces:
    line.add &" {wholeRatio:>7.3f}"
  echo line
  result = not met

proc missedLine(missed: int): string =
  if missed == 1:
    result = "1 row misses the target."
  else:
    result = &"{missed} rows miss the target."

proc verifyPieces(batch: var Batch, name: string, op: PieceOperation) =
  # Runs before the timed rounds: the stream decodes, and has the bytes of `deflate`.
  let context = &"check failed: {name} {$op}"
  verify(context, nimOutput(batch, op, context), batch.raw)
  let whole = deflated(batch.raw, Levels[op])
  verify(context, deflatedInPieces(batch.raw, op), whole, "the bytes of deflate")

proc fastest(batch: var Batch, ops: array[3, Operation]): array[3, Sample] =
  for best in result.mitems:
    best.ns = int64.high
  for round in 0 .. Rounds:
    # Reverse order each round and discard the first round as warmup.
    for i in 0 .. ops.high:
      let at =
        if round mod 2 == 0:
          i
        else:
          ops.high - i
      let reading = sample(batch.run(ops[at]))
      if round > 0:
        result[at].keepBest(reading)

proc pieceRows(
    batch: var Batch,
    dir, name, valgrind: string,
    ops: array[3, Operation],
    table: var seq[string],
): int =
  ## Adds a row to `table` for each of `ops` after the first, the whole-buffer call they
  ## are compared with. Returns how many miss the target.
  for op in ops[1 .. ^1]:
    verifyPieces(batch, name, op)
  let best = batch.fastest(ops)
  let wholeNs = best[0].ns
  var wholeIr = 0'i64
  if valgrind.len != 0:
    wholeIr = instructions(valgrind, dir, ops[0])
  for i in 1 .. ops.high:
    let
      ns = best[i].ns
      ratio = ns / wholeNs
      limit = if name == "zeros": 1.5 else: 1.1
    var mark = "none"
    if PieceSizes[ops[i]] == LargeBuffer:
      if ratio <= limit:
        mark = "met"
      else:
        mark = "missed"
        result += 1
    var line =
      &"{name:<7} {$ops[i]:<11} {ns.float / 1e6:>9.3f} {wholeNs.float / 1e6:>9.3f} " &
      &"{ratio:>7.3f} {mark:<6}"
    if valgrind.len != 0:
      let ir = instructions(valgrind, dir, ops[i])
      line.add &" {ir:>14} {ir / wholeIr:>7.3f}"
    table.add line

proc printPieces(table: seq[string], missed: int, withIr: bool) =
  echo "\nCompressing in pieces, with buffers of 64 KiB or 4 KiB, beside `deflate`."
  echo "The target allows 1.1x the time with 64 KiB (1.5x zeros) and sets none for 4 KiB."
  var header = "Input   Operation   Pieces ms  Whole ms  Time x target"
  if withIr:
    header.add "      Pieces Ir    Ir x"
  echo header
  for line in table:
    echo line
  echo missedLine(missed)

proc printHeader(withIr: bool) =
  echo &"Nim {NimVersion} release | C zlib {zlibVersion()} | best of {Rounds} rounds"
  echo "The target allows 1.2x decode time (1.0x tiny) and 1.5x encode time with 1.005x bytes."
  echo "Piece decode targets 1.2x whole-buffer time with 64 KiB (1.5x noise); 4 KiB has no target."
  var header =
    "Input   Operation      Nim ms   zlib ms  Time x   Nim B / zlib B   Size x target"
  when defined(zippy):
    header.add "  zippy ms    zippy B"
  if withIr:
    header.add "         Nim Ir        zlib Ir    Ir x outside %"
  echo header & " Whole x"

proc benchmark(wantIr: bool) =
  loadZlib()
  let valgrind =
    if wantIr:
      findExe("valgrind")
    else:
      ""
  if wantIr and valgrind.len == 0:
    echo "Cachegrind unavailable (valgrind missing)."
  let scratch = BenchDir.parentDir / ".scratch"
  createDir(scratch)
  let dir = createTempDir("deflate-bench-", "", scratch)
  defer:
    removeDir(dir)
  var missed, missedPieces = 0
  var pieceTable: seq[string] = @[]
  printHeader(valgrind.len != 0)
  for name in ["text", "floats", "noise", "zeros", "tiny", "text64"]:
    let cmd = quoteShellCommand(["python3", "-I", BenchDir / "zlibside.py", name, dir])
    let (output, code) = execCmdEx(cmd)
    if code != 0:
      raise newException(CheckError, &"could not generate {name}: {output.strip()}")
    var batch = loadBatch(dir)
    var wholeNs: int64
    for op in Into .. InflateSmall:
      let miss = row(batch, dir, name, valgrind, op, wholeNs)
      if miss:
        missed += 1
    if batch.raw[0].len > LargeBuffer: # the other inputs fit in one buffer
      for ops in PieceGroups:
        missedPieces += pieceRows(batch, dir, name, valgrind, ops, pieceTable)
  echo missedLine(missed)
  printPieces(pieceTable, missedPieces, valgrind.len != 0)

proc sizeWorker(dir, level: string) =
  let raw = load(dir / "raw")
  for i, packed in deflated(raw, range[0 .. 9](level.parseInt)):
    writeFile(dir / ("nim-" & $i), packed)

proc worker(dir: string, op: Operation, reps: int, side: string) =
  var batch = loadBatch(dir)
  var bytes = 0
  if side in ["zlib", "glue"]:
    loadZlib()
    let context = &"check failed: {$op}, zlib side"
    var z: ZlibRow
    z.initZlib(Levels[op], op in GzipOps, batch.buffer.len, context)
    defer:
      z.close()
    var replay: seq[ZlibPiece] = @[]
    if side == "glue" and op in DecodePieces:
      let size = DecodeSizes[op]
      for i, record in batch.encoded:
        for piece in z.zlibPieces(
          record, batch.pieceBuffer.toOpenArray(0, size - 1), context, i
        ):
          replay.add piece
    for _ in 0 ..< reps:
      if side == "glue":
        z.stubCalls(replay)
      bytes = batch.runZlib(z, op, context)
  else:
    for _ in 0 ..< reps:
      bytes = batch.run(op)
  echo bytes

when isMainModule:
  let args = commandLineParams()
  try:
    if args.len == 5 and args[0] == "--worker":
      worker(args[1], parseEnum[Operation](args[2]), args[3].parseInt, args[4])
    elif args.len == 3 and args[0] == "--size-worker":
      sizeWorker(args[1], args[2])
    elif args.len > 0 and args[0] == "--sizes":
      if findExe("python3").len == 0:
        raise newException(
          CheckError, "The benchmark requires python3 to compare compression sizes."
        )
      let p = startProcess(
        "python3",
        args =
          @["-B", "-E", "-s", BenchDir / "sizes.py", getAppFilename()] & args[1 .. ^1],
        options = {poUsePath, poParentStreams},
      )
      let code = p.waitForExit()
      p.close()
      quit code
    else:
      benchmark("--ir" in args)
  except CheckError, LibraryError:
    echo getCurrentExceptionMsg()
    quit 1
