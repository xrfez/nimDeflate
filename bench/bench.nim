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

  Sample = tuple[ns: int64, bytes: int]
  Batch = object
    raw, encoded, members: seq[string] # members: each record as a gzip file
    buffer: seq[byte]

  CheckError = object of CatchableError

const
  Levels: array[Operation, range[0 .. 9]] = [0, 0, 1, 6, 9, 0, 0, 6]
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

proc verify(context: string, got, want: seq[string]) =
  # Stops at the first record that differs from its original, naming row and side.
  if got.len != want.len:
    raise newException(CheckError, &"{context}: {got.len} records, expected {want.len}")
  for i in 0 ..< want.len:
    if got[i] != want[i]:
      raise newException(CheckError, &"{context}: record {i} differs from the original")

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
  var missed = 0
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
    for op in Operation:
      let miss = row(batch, p, dir, name, valgrind, op)
      if miss:
        missed += 1
  if missed == 1:
    echo "1 row misses the target."
  else:
    echo &"{missed} rows miss the target."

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
