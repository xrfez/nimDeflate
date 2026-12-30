import
  std/[dynlib, monotimes, os, osproc, streams, strformat, strutils, tempfiles, times]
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

  # The layout is zlib's z_stream, including the platform-sized unsigned longs.
  ZStream = object
    nextIn: ptr byte
    availIn: cuint
    totalIn: culong
    nextOut: ptr byte
    availOut: cuint
    totalOut: culong
    msg: cstring
    state: pointer
    zalloc: proc(opaque: pointer, items, size: cuint): pointer {.cdecl.}
    zfree: proc(opaque, address: pointer) {.cdecl.}
    opaque: pointer
    dataType: cint
    adler, reserved: culong

  ZAction = proc(s: ptr ZStream): cint {.cdecl.}
  ZStep = proc(s: ptr ZStream, flush: cint): cint {.cdecl.}
  ZlibRow = object
    stream: ZStream
    reset, finish: ZAction
    step: ZStep
    capacity: int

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
  ReuseBuffer = {Into, GunzipInto}
  Rounds = 10
  BenchDir = currentSourcePath.parentDir

  Libz =
    when defined(windows):
      "(zlib1|zlib).dll"
    elif defined(macosx):
      "libz(.1|).dylib"
    else:
      "libz.so.1"
  ZOk = 0.cint
  ZStreamEnd = 1.cint
  ZFinish = 4.cint

var
  zlibVersion: proc(): cstring {.cdecl.}
  inflateInit2:
    proc(s: ptr ZStream, wbits: cint, version: cstring, size: cint): cint {.cdecl.}
  deflateInit2: proc(
    s: ptr ZStream,
    level, methodId, wbits, memLevel, strategy: cint,
    version: cstring,
    size: cint,
  ): cint {.cdecl.}
  inflateReset, inflateEnd, deflateReset, deflateEnd: ZAction
  inflateStep, deflateStep: ZStep
  deflateBound: proc(s: ptr ZStream, size: culong): culong {.cdecl.}

proc loadZlib() =
  let lib = loadLibPattern(Libz)
  if lib == nil:
    raise newException(CheckError, "The benchmark could not load C zlib.")
  # The benchmark and its workers keep the library loaded for their lifetime.
  template bindSymbol(target, symbol: untyped) =
    target = cast[typeof(target)](lib.checkedSymAddr(symbol))

  bindSymbol(zlibVersion, "zlibVersion")
  bindSymbol(inflateInit2, "inflateInit2_")
  bindSymbol(inflateReset, "inflateReset")
  bindSymbol(inflateStep, "inflate")
  bindSymbol(inflateEnd, "inflateEnd")
  bindSymbol(deflateInit2, "deflateInit2_")
  bindSymbol(deflateReset, "deflateReset")
  bindSymbol(deflateStep, "deflate")
  bindSymbol(deflateEnd, "deflateEnd")
  bindSymbol(deflateBound, "deflateBound")

template checkZlib(call, expected, context, action: untyped) =
  let status = call
  if status != expected:
    raise newException(CheckError, context & ": " & action & " returned " & $status)

proc initZlib(z: var ZlibRow, op: Operation, size: int, context: string) =
  let
    wbits = if op in GzipOps: 31.cint else: 15.cint
    version = zlibVersion()
    streamSize = sizeof(ZStream).cint
  if Levels[op] == 0:
    checkZlib(
      inflateInit2(addr z.stream, wbits, version, streamSize),
      ZOk,
      context,
      "inflateInit2",
    )
    z.reset = inflateReset
    z.step = inflateStep
    z.finish = inflateEnd
    z.capacity = size
  else:
    # Deflate method, default memory level and default strategy.
    checkZlib(
      deflateInit2(addr z.stream, Levels[op].cint, 8, wbits, 8, 0, version, streamSize),
      ZOk,
      context,
      "deflateInit2",
    )
    z.reset = deflateReset
    z.step = deflateStep
    z.finish = deflateEnd
    z.capacity = deflateBound(addr z.stream, size.culong).int

proc zlibRecord(
    z: var ZlibRow, record: string, output: var openArray[byte], context: string, i: int
): int =
  var unused: byte # zlib refuses a nil output, also where it has nothing to write
  let s = addr z.stream
  checkZlib(z.reset(s), ZOk, context, &"record {i} reset")
  s.nextIn = cast[ptr byte](record.cstring)
  s.availIn = record.len.cuint
  s.nextOut =
    if output.len > 0:
      addr output[0]
    else:
      addr unused
  s.availOut = output.len.cuint
  checkZlib(z.step(s, ZFinish), ZStreamEnd, context, &"record {i} finish")
  result = s.totalOut.int

proc zlibInput(batch: var Batch, op: Operation): ptr seq[string] =
  if Levels[op] != 0:
    result = addr batch.raw
  elif op in GzipOps:
    result = addr batch.members
  else:
    result = addr batch.encoded

proc runZlib(batch: var Batch, z: var ZlibRow, op: Operation, context: string): int =
  let records = batch.zlibInput(op)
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

proc zlibOutput(
    batch: var Batch, z: var ZlibRow, op: Operation, context: string
): seq[string] =
  let records = batch.zlibInput(op)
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
  # Runs before the timed rounds: every side must give back the original records.
  let row = &"check failed: {name} {$op}"
  let nimCheck = row & ", Nim side"
  let zlibCheck = row & ", zlib side"
  verify(nimCheck, nimOutput(batch, op, nimCheck), batch.raw)
  verify(zlibCheck, zlibOutput(batch, z, op, zlibCheck), batch.raw)
  when defined(zippy):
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

proc row(batch: var Batch, dir, name, valgrind: string, op: Operation): bool =
  let context = &"check failed: {name} {$op}, zlib side"
  var z: ZlibRow
  z.initZlib(op, batch.buffer.len, context)
  defer:
    discard z.finish(addr z.stream)
  verifyRow(batch, z, name, op)
  var ours, baseline: Sample = (int64.high, 0)
  when defined(zippy):
    var other: Sample = (int64.high, 0)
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
        zippyResult = sample(batch.runZippy(op))
    else:
      when defined(zippy):
        zippyResult = sample(batch.runZippy(op))
      zlibResult = sample(batch.runZlib(z, op, context))
      nimResult = sample(batch.run(op))
    if round > 0:
      ours.keepBest(nimResult)
      baseline.keepBest(zlibResult)
      when defined(zippy):
        other.keepBest(zippyResult)
  let tiny = name == "tiny"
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
    line.add instructionColumns(valgrind, dir, name, op)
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
  var header =
    "Input   Operation      Nim ms   zlib ms  Time x   Nim B / zlib B   Size x target"
  when defined(zippy):
    header.add "  zippy ms    zippy B"
  if withIr:
    header.add "         Nim Ir        zlib Ir    Ir x outside %"
  echo header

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
    for op in Into .. Gzip:
      let miss = row(batch, dir, name, valgrind, op)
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

proc glueReset(s: ptr ZStream): cint {.cdecl.} =
  ZOk

proc glueStep(s: ptr ZStream, flush: cint): cint {.cdecl.} =
  s.totalOut = s.availOut
  result = ZStreamEnd

proc worker(dir: string, op: Operation, reps: int, side: string) =
  var batch = loadBatch(dir)
  var bytes = 0
  if side in ["zlib", "glue"]:
    loadZlib()
    let context = &"check failed: {$op}, zlib side"
    var z: ZlibRow
    z.initZlib(op, batch.buffer.len, context)
    if side == "glue":
      z.reset = glueReset
      z.step = glueStep
    defer:
      discard z.finish(addr z.stream)
    for _ in 0 ..< reps:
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
