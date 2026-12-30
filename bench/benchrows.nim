## Benchmark operations and their targets for time and size.

import std/algorithm

type
  TargetMark* {.pure.} = enum
    ## Outcome of applying the targets for a benchmark row.
    NoTarget = "none"
    Met = "met"
    NotDecided = "not decided"
    Missed = "missed"

  Operation* {.pure.} = enum
    ## Operations timed by the benchmark, including buffer-size variants.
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

  PieceOperation* = range[Pieces1Large .. Pieces6Small]
    ## Compression operations that pass input and take output in pieces.
  Ratios* = tuple[fastest, median: float] ## One side's time over the other's.

const
  LargeBuffer* = 65536 ## Size of the large piece buffer in bytes.
  SmallBuffer* = 4096 ## Size of the small piece buffer in bytes.
  PieceSizes*: array[PieceOperation, int] =
    [LargeBuffer, SmallBuffer, LargeBuffer, SmallBuffer]
    ## Input and output buffer size in bytes for each piece compression operation.

func median(ns: openArray[float]): float =
  let ordered = sorted(ns)
  result = (ordered[ordered.high div 2] + ordered[ordered.len div 2]) / 2

func ratios*(ours, theirs: openArray[float]): Ratios =
  ## Compares the fastest and median pass times of two sets of rounds.
  (min(ours) / min(theirs), median(ours) / median(theirs))

func timeMark(ratio: Ratios, target: float): TargetMark =
  if ratio.fastest <= target and ratio.median <= target:
    result = Met
  elif ratio.fastest > target and ratio.median > target:
    result = Missed
  else:
    result = NotDecided

func rowMark*(
    op: Operation, name: string, time: Ratios, sizeRatio: float, whole: Ratios
): TargetMark =
  ## Applies the time and size targets for a row comparing with zlib.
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

func pieceMark*(op: PieceOperation, name: string, ratio: Ratios): TargetMark =
  ## Applies the time target for piecewise compression compared with whole-buffer compression.
  if PieceSizes[op] == LargeBuffer:
    result = timeMark(ratio, if name == "zeros": 1.5 else: 1.1)
  else:
    result = NoTarget

static:
  # Seen to fail with either ratio left out of `timeMark`, the fastest round or the
  # median taken for the other, the rounds left unsorted, and the size limit removed.
  const
    theirs = [100.0, 100, 100, 100]
    under = [115.0, 119, 110, 115]
    split = [115.0, 140, 135, 110] # fastest 1.10, median 1.25
    over = [140.0, 125, 135, 130]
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
