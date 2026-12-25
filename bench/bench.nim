import std/[monotimes, os, osproc, streams, strformat, strutils, tempfiles, times]
import nimDeflate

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
    Pieces1Large = "pieces-1"
    Pieces1Small = "pieces-1 4K"
    Pieces6Large = "pieces-6"
    Pieces6Small = "pieces-6 4K"

  PieceOperation = range[Pieces1Large .. Pieces6Small]
  Sample = tuple[ns: int64, bytes: int]
  Batch = object
    raw, encoded, members: seq[string] # members: each record as a gzip file
    buffer: seq[byte]

  CheckError = object of CatchableError

const
  Levels: array[Operation, range[0 .. 9]] = [0, 0, 1, 6, 9, 0, 0, 6, 1, 1, 6, 6]
  LargeBuffer = 65536
  SmallBuffer = 4096
  # The size of the input and of the output buffer.
  PieceSizes: array[PieceOperation, int] =
    [LargeBuffer, SmallBuffer, LargeBuffer, SmallBuffer]
  # `deflate` at a level and the same in pieces, for one set of rows each.
  PieceGroups =
    [[Level1, Pieces1Large, Pieces1Small], [Level6, Pieces6Large, Pieces6Small]]
  GzipOps = {Gunzip, GunzipInto, Gzip}
  Rounds = 10
  BenchDir = currentSourcePath.parentDir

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

proc verifyStatus(output: Inflated | InflateResult, context: string, i: int) =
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
  of Pieces1Large .. Pieces6Small:
    result = decoded(deflatedInPieces(batch.raw, op), batch.raw, op, context)

proc zlibRequest(op: Operation): string =
  # zlibside.py takes the level (0: decode) and zlib's wbits (31: gzip).
  let wbits = if op in GzipOps: 31 else: 15
  &"{Levels[op]} {wbits}"

proc zlibOutput(
    p: Process, dir: string, op: Operation, raw: seq[string], context: string
): seq[string] =
  p.inputStream.writeLine("check " & zlibRequest(op))
  p.inputStream.flush()
  discard p.outputStream.readLine()
  let saved = load(dir / "python-out")
  if Levels[op] == 0:
    result = saved
  else:
    result = decoded(saved, raw, op, context)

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

proc verifyRow(batch: var Batch, p: Process, dir, name: string, op: Operation) =
  # Runs before the timed rounds: every side must give back the original records.
  let row = &"check failed: {name} {$op}"
  let nimCheck = row & ", Nim side"
  let zlibCheck = row & ", zlib side"
  verify(nimCheck, nimOutput(batch, op, nimCheck), batch.raw)
  verify(zlibCheck, zlibOutput(p, dir, op, batch.raw, zlibCheck), batch.raw)
  when defined(zippy):
    let zippyCheck = row & ", zippy side"
    verify(zippyCheck, zippyOutput(batch, op, zippyCheck), batch.raw)

proc sampleZlib(p: Process, op: Operation): tuple[measured: Sample, loopNs: int64] =
  p.inputStream.writeLine(zlibRequest(op))
  p.inputStream.flush()
  let fields = p.outputStream.readLine().splitWhitespace()
  result = ((fields[0].parseBiggestInt, fields[1].parseInt), fields[2].parseBiggestInt)

template sample(body: untyped): Sample =
  let start = getMonoTime()
  let bytes = body
  ((getMonoTime() - start).inNanoseconds, bytes)

proc keepBest(best: var Sample, reading: Sample) =
  if reading.ns < best.ns:
    best = reading

proc instructions(valgrind, dir: string, op: Operation): int64 =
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
      ]
    )
    let (output, code) = execCmdEx(cmd)
    if code != 0:
      quit output
    for line in lines(report):
      if line.startsWith("summary: "):
        counts[reps] = parseBiggestInt(line.substr(9).strip())
  result = counts[1] - counts[0]

proc meetsBar(op: Operation, tiny: bool, timeRatio, sizeRatio: float): bool =
  if Levels[op] == 0:
    result = timeRatio <= (if tiny: 1.0 else: 1.2)
  else:
    result = timeRatio <= 1.5 and sizeRatio <= 1.005

proc row(
    batch: var Batch, p: Process, dir, name, valgrind: string, op: Operation
): bool =
  verifyRow(batch, p, dir, name, op)
  var ours, baseline: Sample = (int64.high, 0)
  var loopNs = int64.high
  when defined(zippy):
    var other: Sample = (int64.high, 0)
  for round in 0 .. Rounds:
    # Reverse order each round and discard the first round as warmup.
    var
      nimResult: Sample
      zlibResult: tuple[measured: Sample, loopNs: int64]
    when defined(zippy):
      var zippyResult: Sample
    if round mod 2 == 0:
      nimResult = sample(batch.run(op))
      zlibResult = sampleZlib(p, op)
      when defined(zippy):
        zippyResult = sample(batch.runZippy(op))
    else:
      when defined(zippy):
        zippyResult = sample(batch.runZippy(op))
      zlibResult = sampleZlib(p, op)
      nimResult = sample(batch.run(op))
    if round > 0:
      ours.keepBest(nimResult)
      baseline.keepBest(zlibResult.measured)
      loopNs = min(loopNs, zlibResult.loopNs)
      when defined(zippy):
        other.keepBest(zippyResult)
  let tiny = name == "tiny"
  if tiny:
    baseline.ns = max(1'i64, baseline.ns - loopNs)
  let
    comp = Levels[op] != 0
    timeRatio = ours.ns / baseline.ns
    sizeRatio = ours.bytes / baseline.bytes
    size =
      if comp:
        &"{ours.bytes:>8}/{baseline.bytes:<8} {sizeRatio:>7.3f}"
      else:
        " ".repeat(25)
    met = meetsBar(op, tiny, timeRatio, sizeRatio)
    mark = if met: "met" else: "missed"
  var line =
    &"{name:<7} {$op:<11} {ours.ns.float / 1e6:>9.3f} " &
    &"{baseline.ns.float / 1e6:>9.3f} {timeRatio:>7.3f} {size} {mark:<6}"
  when defined(zippy):
    line.add &" {other.ns.float / 1e6:>9.3f}"
    if comp:
      line.add &" {other.bytes:>10}"
    else:
      line.add " ".repeat(11)
  if valgrind.len != 0:
    line.add &" {instructions(valgrind, dir, op):>14}"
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

proc benchmark(wantIr: bool) =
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
  for idx, name in ["text", "floats", "noise", "zeros", "tiny", "text64"]:
    let p = startProcess(
      "python3",
      args = ["-I", BenchDir / "zlibside.py", name, dir],
      options = {poUsePath, poStdErrToStdOut},
    )
    defer:
      p.inputStream.close()
      discard p.waitForExit()
      p.close()
    let versions = p.outputStream.readLine()
    var batch = loadBatch(dir)
    if idx == 0:
      echo &"Nim {NimVersion} release | Python / zlib {versions} | best of {Rounds} rounds"
      echo "Tiny zlib ms includes Python loop overhead with a measured empty-loop time subtracted."
      echo "The target allows 1.2x decode time (1.0x tiny) and 1.5x encode time with 1.005x bytes."
      var header =
        "Input   Operation      Nim ms   zlib ms  Time x   Nim B / zlib B   Size x target"
      when defined(zippy):
        header.add "  zippy ms    zippy B"
      if valgrind.len != 0:
        header.add "         Nim Ir"
      echo header
    for op in Into .. Gzip:
      let miss = row(batch, p, dir, name, valgrind, op)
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

when isMainModule:
  let args = commandLineParams()
  if args.len == 4 and args[0] == "--worker":
    var batch = loadBatch(args[1])
    let op = parseEnum[Operation](args[2])
    var bytes = 0
    for _ in 0 ..< args[3].parseInt:
      bytes = batch.run(op)
    echo bytes
  elif args.len == 3 and args[0] == "--size-worker":
    sizeWorker(args[1], args[2])
  elif args.len > 0 and args[0] == "--sizes":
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
    try:
      benchmark("--ir" in args)
    except CheckError as err:
      echo err.msg
      quit 1
