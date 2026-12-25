## Input and output partitions shared by the tests of the decoders and the compressor.

import std/[assertions, random]
import nimDeflate/[inflate, pieceblocks]

type Cuts* = object
  firstIn*, firstOut*, inChunk*, outChunk*: int

template feedState(r: BlockResult): FeedState =
  r.stop

template feedState(r: auto): FeedState =
  r.state

proc checkSchedule*(
    s: var auto,
    resume: auto,
    raw: openArray[byte],
    want: Inflated,
    cuts: Cuts,
    name: string,
    dst: var seq[byte],
    late = false,
    needsFinal = false,
    allowsTrailingLookahead = false,
    dropsFinal = false,
) =
  ## Feeds `raw` as `cuts` says and compares with `want`: its `data` is the output, its
  ## `used` the input a finished stream has taken. With `dropsFinal` the calls after the
  ## one that took the last input leave `final` out.
  var
    inPos, outPos = 0
    inEnd = min(raw.len, cuts.firstIn)
    room = cuts.firstOut
    final = inEnd == raw.len and not late
    ended = false
  for _ in 0 .. raw.len + want.data.len + 3:
    dst[room] = 0xA5
    let r =
      if inPos < inEnd:
        resume(
          s, raw.toOpenArray(inPos, inEnd - 1), dst.toOpenArray(0, room - 1), final
        )
      else:
        resume(s, [], dst.toOpenArray(0, room - 1), final)
    doAssert r.consumed in 0 .. inEnd - inPos, name & ": input count exceeds buffer"
    doAssert r.written in 0 .. room, name & ": output count exceeds buffer"
    doAssert dst[room] == 0xA5, name & ": wrote beyond room"
    inPos += r.consumed
    ended = ended or (final and inPos == raw.len)
    final = final and not (dropsFinal and ended)
    doAssert r.used in 0'i64 .. inPos.int64, name & ": used exceeds accepted input"
    doAssert outPos + r.written <= want.data.len, name & ": excess output"
    if r.written > 0:
      doAssert equalMem(addr dst[0], addr want.data[outPos], r.written),
        name & ": output bytes differ"
    outPos += r.written
    doAssert r.total == outPos.int64, name & ": total differs"
    case feedState(r)
    of fsDone:
      doAssert r.status == want.status,
        name & ": got " & $r.status & ", expected " & $want.status
      doAssert outPos == want.data.len, name & ": output length differs"
      doAssert r.used == want.used.int64, name & ": terminal used differs"
      if r.status == isOk or (r.status == isTrailing and not allowsTrailingLookahead):
        doAssert inPos == want.used, name & ": accepted input past stream end"
      if needsFinal and r.status == isOk:
        doAssert ended, name & ": reported isOk before final"
      let again = resume(s, [0xFF'u8], dst, true)
      doAssert feedState(again) == fsDone, name & ": reopened a finished stream"
      doAssert again.status == r.status and again.used == r.used and
        again.total == r.total and again.consumed == 0 and again.written == 0,
        name & ": advanced after completion"
      return
    of fsNeedInput:
      doAssert not (final or ended), name & ": asked for input after final"
      doAssert inPos == inEnd, name & ": asked for input with bytes left"
      inEnd = min(inEnd + cuts.inChunk, raw.len)
      final = inEnd == raw.len and (not late or (inPos == inEnd))
    of fsNeedOutput:
      doAssert r.written == room, name & ": asked for output with room left"
    room = cuts.outChunk
  doAssert false, name & ": calls did not advance"

proc everyPair*(raw: openArray[byte], size: int, name: string, expected, check: auto) =
  var dst = newSeq[byte](size + 2)
  for limit in -1 .. size + 1:
    let want = expected(raw, limit)
    for i in 0 .. raw.len:
      for o in 0 .. size + 1:
        for late in [false, true]:
          check(
            raw,
            limit,
            want,
            Cuts(firstIn: i, firstOut: o, inChunk: max(1, raw.len), outChunk: size + 1),
            name,
            dst,
            late,
          )

proc everyCut*(raw: openArray[byte], size: int, name: string, expected, check: auto) =
  let room = size + 1
  var dst = newSeq[byte](room + 1)
  let want = expected(raw, room)
  doAssert want.status == isOk and want.data.len == size, name & ": invalid fixture"
  for i in 0 .. raw.len:
    check(
      raw,
      room,
      want,
      Cuts(firstIn: i, firstOut: room, inChunk: raw.len, outChunk: room),
      name,
      dst,
    )
    if i < raw.len:
      let short = expected(raw.toOpenArray(0, i - 1), room)
      for late in [false, true]:
        check(
          raw.toOpenArray(0, i - 1),
          room,
          short,
          Cuts(firstIn: 1, firstOut: room, inChunk: raw.len, outChunk: room),
          name,
          dst,
          late,
        )
  for o in 0 .. room:
    check(
      raw,
      room,
      want,
      Cuts(firstIn: raw.len, firstOut: o, inChunk: raw.len, outChunk: room),
      name,
      dst,
    )
  for limit in 0 .. room:
    check(
      raw,
      limit,
      expected(raw, limit),
      Cuts(firstIn: raw.len, firstOut: room, inChunk: raw.len, outChunk: room),
      name,
      dst,
    )
  for late in [false, true]:
    check(
      raw,
      room,
      want,
      Cuts(firstIn: 1, firstOut: 1, inChunk: 1, outChunk: 1),
      name,
      dst,
      late,
    )
  var rng = initRand(1951)
  for _ in 0 ..< 12:
    let inChunk = rng.rand(1 .. 93)
    let outChunk = rng.rand(1 .. min(67, room))
    let cuts = Cuts(
      firstIn: rng.rand(0 .. inChunk),
      firstOut: rng.rand(0 .. outChunk),
      inChunk: inChunk,
      outChunk: outChunk,
    )
    check(raw, room, want, cuts, name, dst, late = rng.rand(1) == 1)
