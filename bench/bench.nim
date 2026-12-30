import
  std/[
    algorithm, cpuinfo, monotimes, os, osproc, streams, strformat, strutils, tempfiles,
    times,
  ]
import nimDeflate
import ./zlibbench

when defined(zippy):
  import zippy

when defined(avx2):
  # The CPU check itself must run before any of the tuned Nim code.
  {.
    emit: """
#include <cpuid.h>
#include <stdio.h>
#include <stdlib.h>

__attribute__((constructor, target("arch=x86-64")))
static void checkBenchmarkCpu(void) {
  const unsigned features = bit_SSE3 | bit_SSSE3 | bit_CMPXCHG16B | bit_SSE4_1 |
    bit_SSE4_2 | bit_POPCNT | bit_FMA | bit_MOVBE | bit_F16C;
  const unsigned bmi = bit_BMI | bit_BMI2;
  const unsigned extended = bit_LAHF_LM | bit_LZCNT;
  unsigned a, b, c, d;
  __builtin_cpu_init();
  if (!__builtin_cpu_supports("avx2") ||
      !__get_cpuid(1, &a, &b, &c, &d) || (c & features) != features ||
      !__get_cpuid_count(7, 0, &a, &b, &c, &d) || (b & bmi) != bmi ||
      !__get_cpuid(0x80000001, &a, &b, &c, &d) || (c & extended) != extended) {
    puts("The AVX2 benchmark requires an x86-64-v3 CPU.");
    exit(EXIT_SUCCESS);
  }
}
"""
  .}

{.
  emit: """
#if defined(__clang__)
#define BENCH_CC "Clang " __clang_version__
#elif defined(__GNUC__)
#define BENCH_CC "GCC " __VERSION__
#elif defined(_MSC_FULL_VER)
#define BENCH_STRING_VALUE(n) #n
#define BENCH_STRING(n) BENCH_STRING_VALUE(n)
#define BENCH_CC "MSVC " BENCH_STRING(_MSC_FULL_VER)
#else
#define BENCH_CC "unknown"
#endif
#ifdef __AVX2__
#define BENCH_BUILD "x86-64-v3 (AVX2)"
#else
#define BENCH_BUILD "ordinary"
#endif
"""
.}
var cCompiler {.importc: "BENCH_CC", nodecl.}: cstring
var cBuild {.importc: "BENCH_BUILD", nodecl.}: cstring

const
  Rounds = 10
  # One pass of a short row takes well under a millisecond, too little for the clock.
  SampleNs = 20_000_000

type
  TargetMark {.pure.} = enum
    NoTarget = "none"
    Met = "met"
    NotDecided = "not decided"
    Missed = "missed"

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
  Side = object ## What the rounds of one row measured for one implementation.
    passes: int # how often one sample repeats the row's work, the same in every round
    ns: array[Rounds, float] # the time of one pass, per round
    bytes: int # the bytes one pass wrote

  Ratios = tuple[fastest, median: float] ## One side's time over the other's.
  Timings = object
    ours, baseline: Side
    when defined(zippy):
      other: Side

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

proc instructions(valgrind, dir: string, op: Operation, side = "nim"): int64 =
  let report = dir / "cachegrind"
  var counts: array[2, int64]
  for reps in 0 .. 1:
    # Clear the previous worker's report before starting this one.
    writeFile(report, "")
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
  if counts[0] <= 0 or result <= 0:
    raise newException(
      CheckError, &"check failed: {$op}, {side} side, no instruction count"
    )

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

func median(ns: openArray[float]): float =
  let ordered = sorted(ns)
  result = (ordered[ordered.high div 2] + ordered[ordered.len div 2]) / 2

func ratios(ours, theirs: openArray[float]): Ratios =
  (min(ours) / min(theirs), median(ours) / median(theirs))

func timeMark(ratio: Ratios, target: float): TargetMark =
  if ratio.fastest <= target and ratio.median <= target:
    result = Met
  elif ratio.fastest > target and ratio.median > target:
    result = Missed
  else:
    result = NotDecided

func rowMark(
    op: Operation, name: string, time: Ratios, sizeRatio: float, whole: Ratios
): TargetMark =
  case op
  of InflateLarge:
    result = timeMark(whole, if name == "noise": 1.5 else: 1.2)
  of InflateSmall:
    result = NoTarget
  of Into, Limited, Gunzip, GunzipInto:
    result = timeMark(time, if name == "tiny": 1.0 else: 1.2)
  else:
    result =
      if sizeRatio > 1.005:
        Missed
      else:
        timeMark(time, 1.5)

func pieceMark(op: PieceOperation, name: string, ratio: Ratios): TargetMark =
  if PieceSizes[op] == LargeBuffer:
    result = timeMark(ratio, if name == "zeros": 1.5 else: 1.1)
  else:
    result = NoTarget

static:
  # Seen to fail with either ratio left out of `timeMark`, the fastest round or the
  # median taken for the other, and the size limit removed.
  const
    theirs = [100.0, 100, 100, 100]
    under = [110.0, 115, 115, 119]
    split = [110.0, 115, 135, 140] # fastest 1.10, median 1.25
    over = [125.0, 130, 135, 140]
  doAssert ratios(split, theirs) == (1.1, 1.25), "the two ratios of made-up rounds"
  doAssert rowMark(Into, "text64", ratios(under, theirs), 1, (0.0, 0.0)) == Met,
    "both under the target meet it"
  doAssert rowMark(Into, "text64", ratios(split, theirs), 1, (0.0, 0.0)) == NotDecided,
    "fastest under and median over is not decided"
  doAssert rowMark(Into, "text64", ratios(over, theirs), 1, (0.0, 0.0)) == Missed,
    "both over miss"
  doAssert timeMark((1.3, 1.1), 1.2) == NotDecided, "only the fastest is over"
  doAssert timeMark((1.2, 1.2), 1.2) == Met, "the target itself meets"
  doAssert rowMark(Level6, "text64", (1.0, 1.0), 1.006, (0.0, 0.0)) == Missed,
    "size misses are exact"
  doAssert rowMark(Level6, "text64", (1.0, 1.0), 1.005, (0.0, 0.0)) == Met,
    "size may meet exactly"
  doAssert rowMark(Into, "tiny", (1.15, 1.15), 1, (0.0, 0.0)) == Missed,
    "tiny decode targets parity"
  doAssert rowMark(InflateLarge, "noise", (1.0, 1.0), 1, (1.45, 1.55)) == NotDecided,
    "noise uses its own target on the whole-buffer ratios"
  doAssert rowMark(InflateSmall, "text64", (1.0, 1.0), 1, (2.0, 2.0)) == NoTarget,
    "4 KiB decode has no target"
  doAssert pieceMark(Pieces1Small, "text", (2.0, 2.0)) == NoTarget,
    "4 KiB encode has no target"
  doAssert pieceMark(Pieces1Large, "text", (1.05, 1.15)) == NotDecided,
    "64 KiB encode targets 1.1"
  doAssert pieceMark(Pieces1Large, "zeros", (1.35, 1.35)) == Met,
    "zeros use their own target"

template passesIn(work: untyped): int =
  ## Runs `work` until `SampleNs` have gone by and counts the runs.
  var passes = 0
  let start = getMonoTime()
  while (getMonoTime() - start).inNanoseconds < SampleNs:
    discard work
    inc passes
  passes

template sample(side: var Side, round: int, work: untyped) =
  ## Times `side.passes` runs of `work`. Round 0 is the warmup and is not kept.
  let start = getMonoTime()
  for _ in 1 .. side.passes:
    side.bytes = work
  if round > 0:
    side.ns[round - 1] = (getMonoTime() - start).inNanoseconds / side.passes

proc timings(
    batch: var Batch, z: var ZlibRow, op: Operation, context: string
): Timings =
  result = Timings()
  result.ours.passes = passesIn(batch.run(op))
  result.baseline.passes = passesIn(batch.runZlib(z, op, context))
  when defined(zippy):
    if op notin DecodePieces:
      result.other.passes = passesIn(batch.runZippy(op))
  for round in 0 .. Rounds:
    # Reverse order each round.
    if round mod 2 == 0:
      result.ours.sample(round, batch.run(op))
      result.baseline.sample(round, batch.runZlib(z, op, context))
      when defined(zippy):
        if op notin DecodePieces:
          result.other.sample(round, batch.runZippy(op))
    else:
      when defined(zippy):
        if op notin DecodePieces:
          result.other.sample(round, batch.runZippy(op))
      result.baseline.sample(round, batch.runZlib(z, op, context))
      result.ours.sample(round, batch.run(op))

proc row(
    batch: var Batch,
    dir, name, valgrind: string,
    op: Operation,
    wholeNs: var array[Rounds, float],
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
    time = ratios(ours.ns, baseline.ns)
    sizeRatio = ours.bytes / baseline.bytes
    size =
      if comp:
        &"{ours.bytes:>8}/{baseline.bytes:<8} {sizeRatio:>7.3f}"
      else:
        " ".repeat(25)
    whole =
      if op in DecodePieces:
        ratios(ours.ns, wholeNs)
      else:
        (0.0, 0.0)
    mark = rowMark(op, name, time, sizeRatio, whole)
  var line =
    &"{name:<7} {$op:<11} {min(ours.ns) / 1e6:>9.3f} " &
    &"{min(baseline.ns) / 1e6:>9.3f} {time.fastest:>7.3f} {time.median:>7.3f} " &
    &"{size} {$mark:<11}"
  when defined(zippy):
    if op in DecodePieces:
      line.add " ".repeat(21)
    else:
      line.add &" {min(best.other.ns) / 1e6:>9.3f}"
      if comp:
        line.add &" {best.other.bytes:>10}"
      else:
        line.add " ".repeat(11)
  if valgrind.len != 0:
    line.add instructionColumns(valgrind, dir, name, op)
  if op in DecodePieces:
    line.add &" {whole.fastest:>7.3f} {whole.median:>7.3f}"
  echo line
  result = mark == Missed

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

proc pieceTimings(batch: var Batch, ops: array[3, Operation]): array[3, Side] =
  result = default(array[3, Side])
  for i, op in ops:
    result[i].passes = passesIn(batch.run(op))
  for round in 0 .. Rounds:
    # Reverse order each round.
    for i in 0 .. ops.high:
      let at =
        if round mod 2 == 0:
          i
        else:
          ops.high - i
      result[at].sample(round, batch.run(ops[at]))

proc pieceRows(
    batch: var Batch, dir, name, valgrind: string, ops: array[3, Operation]
): int =
  ## Prints a row for each of `ops` after the first, the whole-buffer call they
  ## are compared with. Returns how many miss the target.
  for op in ops[1 .. ^1]:
    verifyPieces(batch, name, op)
  let
    best = batch.pieceTimings(ops)
    whole = best[0].ns
  var wholeIr = 0'i64
  if valgrind.len != 0:
    wholeIr = instructions(valgrind, dir, ops[0])
  for i in 1 .. ops.high:
    let
      ratio = ratios(best[i].ns, whole)
      mark = pieceMark(ops[i], name, ratio)
    if mark == Missed:
      result += 1
    var line =
      &"{name:<7} {$ops[i]:<11} {min(best[i].ns) / 1e6:>9.3f} " &
      &"{min(whole) / 1e6:>9.3f} {ratio.fastest:>7.3f} {ratio.median:>7.3f} {$mark:<11}"
    if valgrind.len != 0:
      let ir = instructions(valgrind, dir, ops[i])
      line.add &" {ir:>14} {ir / wholeIr:>7.3f}"
    echo line

proc printPieceHeader(withIr: bool) =
  echo "\nCompressing in pieces, with buffers of 64 KiB or 4 KiB, beside `deflate`."
  echo "The target allows 1.1x the time with 64 KiB (1.5x zeros) and sets none for 4 KiB."
  var header = "Input   Operation   Pieces ms  Whole ms  Time x   Med x target     "
  if withIr:
    header.add "      Pieces Ir    Ir x"
  echo header

proc processorName(): string =
  when defined(linux):
    let (output, _) = execCmdEx("LC_ALL=C lscpu")
    result = "unknown"
    for line in output.splitLines():
      if line.startsWith("Model name:"):
        result = line.substr("Model name:".len).strip()
        break
  elif defined(macosx):
    let (output, _) = execCmdEx("sysctl -n machdep.cpu.brand_string")
    result = output.strip()
  else:
    result = getEnv("PROCESSOR_IDENTIFIER", "unknown")

when defined(posix):
  proc getloadavg(
    load: ptr cdouble, len: cint
  ): cint {.importc, cdecl, header: "<stdlib.h>".}

proc loadAverage(): string =
  result = "unavailable"
  when defined(posix):
    var load: array[3, cdouble]
    if getloadavg(addr load[0], load.len.cint) == load.len.cint:
      result = &"{load[0]:.2f}, {load[1]:.2f}, {load[2]:.2f}"

proc printHeader(withIr: bool) =
  echo "The target allows 1.2x decode time (1.0x tiny) and 1.5x encode time with 1.005x bytes."
  echo "Piece decode targets 1.2x whole-buffer time with 64 KiB (1.5x noise); 4 KiB has no target."
  echo "Time x compares the fastest rounds, Med x the medians: not decided if only one meets."
  echo "C zlib is the system's library in both builds."
  var header =
    "Input   Operation      Nim ms   zlib ms  Time x   Med x   Nim B / zlib B   Size x target     "
  when defined(zippy):
    header.add "  zippy ms    zippy B"
  if withIr:
    header.add "         Nim Ir        zlib Ir    Ir x outside %"
  echo header & " Whole x   Med x"

proc benchmark(wantIr: bool) =
  let
    date = now().utc.format("yyyy-MM-dd HH:mm:ss") & " UTC"
    root = BenchDir.parentDir
    (revision, gitCode) = execCmdEx("git rev-parse HEAD", workingDir = root)
    commit =
      if gitCode == 0:
        # A run may leave files of its own in the checkout, as the workflow's tables do.
        let (status, code) = execCmdEx(
          "git status --porcelain --untracked-files=no -- .", workingDir = root
        )
        revision.strip() & (if code == 0 and status.len != 0: " (modified)" else: "")
      else:
        "unknown"
    processor = processorName()
    processors = cpuinfo.countProcessors()
  loadZlib()
  let valgrind =
    if wantIr:
      findExe("valgrind")
    else:
      ""
  if wantIr and valgrind.len == 0:
    echo "Cachegrind unavailable (valgrind missing)."
  let scratch = root / ".scratch"
  createDir(scratch)
  let runDir = createTempDir("deflate-bench-", "", scratch)
  defer:
    removeDir(runDir)
  var missed, missedPieces = 0
  var pieceInputs: seq[string] = @[]
  echo &"Nim {NimVersion} release ({cBuild}) | C compiler {cCompiler} | C zlib {zlibVersion()}"
  echo &"{processor} | {processors} logical processors | {Rounds} rounds"
  echo &"{date} | commit {commit}"
  echo &"Load average (1, 5, 15 min): start {loadAverage()}"
  printHeader(valgrind.len != 0)
  for name in ["text", "floats", "noise", "zeros", "tiny", "text64"]:
    let dir = runDir / name
    createDir(dir)
    let cmd = quoteShellCommand(["python3", "-I", BenchDir / "zlibside.py", name, dir])
    let (output, code) = execCmdEx(cmd)
    if code != 0:
      raise newException(CheckError, &"could not generate {name}: {output.strip()}")
    var batch = loadBatch(dir)
    var wholeNs: array[Rounds, float]
    for op in Into .. InflateSmall:
      let miss = row(batch, dir, name, valgrind, op, wholeNs)
      if miss:
        missed += 1
    if batch.raw[0].len > LargeBuffer: # the other inputs fit in one buffer
      pieceInputs.add name
  echo missedLine(missed)
  printPieceHeader(valgrind.len != 0)
  for name in pieceInputs:
    let dir = runDir / name
    var batch = loadBatch(dir)
    for ops in PieceGroups:
      missedPieces += pieceRows(batch, dir, name, valgrind, ops)
  echo missedLine(missedPieces)
  echo &"Load average (1, 5, 15 min): end {loadAverage()}"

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
