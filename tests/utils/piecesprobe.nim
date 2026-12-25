## Decoding in pieces, cut where the input says, judged by the whole-buffer calls.
## The output ends at 64 KiB, so the history ring wraps once at most.
## Stricter than `feed`'s doc comments: "a byte past written", "asked for room with room left".

import std/assertions
import nimDeflate/[gunzip, inflate, pieces]
from deflatewrite import zlibWrap
from inflateprobe import gzipMember

const
  HeadSize* = 11 ## The bytes of an input before its stream: see `probePieces`.
  Unwritten = 0xA5'u8
  MaxRoom = 64 * 1024

type
  Plan = object ## What the head of an input asks for.
    format: DeflateFormat
    finalAlone: bool ## `final` comes in a call of its own, after the last bytes
    limit: int
    pieces, rooms: array[4, int] ## sizes of input and output, each taken in turn

  Run = object ## One stream on its way through `feed`.
    inflater: Inflater
    limit: int
    header: int ## the input bytes after which the header is accepted
    accepted: int
    rooms: array[4, seq[byte]] ## each one byte longer than what is offered of it
    calls: int
    output: seq[byte]

proc unwrittenBytes(): array[MaxRoom + 1, byte] =
  for b in result.mitems:
    b = Unwritten

let untouched = unwrittenBytes()

proc newRoom(size: int): seq[byte] =
  ## Room for `size` bytes and one more, which `feedInto` does not offer.
  result = newSeqUninit[byte](size + 1)
  copyMem(addr result[0], addr untouched[0], result.len)

func sizeFor(b: byte): int =
  ## 0 to 191 as they are, then steps of 1 KiB up to `MaxRoom`.
  if b < 192:
    b.int
  else:
    (b.int - 191) * 1024

func sizesOf(head: openArray[byte]): array[4, int] =
  ## Four sizes, not all zero: such a cycle would never move on.
  result = [sizeFor(head[0]), sizeFor(head[1]), sizeFor(head[2]), sizeFor(head[3])]
  if result == [0, 0, 0, 0]:
    result[3] = 1

func planOf(input: openArray[byte]): Plan =
  var head: array[HeadSize, byte]
  for i in 0 ..< min(input.len, HeadSize):
    head[i] = input[i]
  const Formats = [dfRaw, dfZlib, dfGzip, dfGzip]
  result = Plan(
    format: Formats[head[0] and 3],
    finalAlone: (head[0] and 4) != 0,
    limit: (head[1].int or (head[2].int shl 8)) - 1,
    pieces: sizesOf(head.toOpenArray(3, 6)),
    rooms: sizesOf(head.toOpenArray(7, 10)),
  )

proc decodeWhole(src: openArray[byte], format: DeflateFormat, limit: int): Inflated =
  case format
  of dfRaw:
    inflateRaw(src, limit)
  of dfZlib:
    inflate(src, limit)
  of dfGzip:
    gunzip(src, limit)

proc headerEnd(src: openArray[byte], format: DeflateFormat): int =
  ## The fewest bytes of `src` whose header the whole-buffer call accepts, `int.high`
  ## when it accepts none. It leaves `used` at 0 until then.
  proc accepted(src: openArray[byte], n: int): bool =
    n > 0 and decodeWhole(src.toOpenArray(0, n - 1), format, 0).used > 0

  if format == dfRaw:
    result = 0
  elif not accepted(src, src.len):
    result = int.high
  else:
    var refused = 0
    result = src.len
    while result - refused > 1:
      let middle = (refused + result) div 2
      if accepted(src, middle):
        result = middle
      else:
        refused = middle

proc initRun(src: openArray[byte], plan: Plan): Run =
  result = Run(
    inflater: initInflater(plan.format, plan.limit),
    limit: max(plan.limit, 0),
    header: headerEnd(src, plan.format),
  )
  for i, size in plan.rooms:
    result.rooms[i] = newRoom(size)

proc feedInto(
    s: var Inflater, src: openArray[byte], room: var seq[byte], final: bool
): FeedResult =
  ## One call that is offered all of `room` but its last byte, and what each call
  ## promises. Leaves the written bytes in `room`.
  let offered = room.high
  if offered == 0:
    var none: seq[byte] = @[] # no storage at all
    result = s.feed(src, none, final)
  else:
    result = s.feed(src, room.toOpenArray(0, offered - 1), final)
  doAssert result.consumed in 0 .. src.len, "consumed is not within the input offered"
  doAssert result.written in 0 .. offered, "written is not within the room offered"
  doAssert equalMem(
    addr room[result.written], addr untouched[0], room.len - result.written
  ), "a byte past written changed"
  case result.state
  of fsNeedInput:
    doAssert not final, "asked for input after final"
    doAssert result.consumed == src.len, "asked for input with bytes left"
  of fsNeedOutput:
    doAssert result.written == offered, "asked for room with room left"
  of fsDone:
    discard

proc step(run: var Run, src: openArray[byte], final: bool): FeedResult =
  ## One call with the next room, and the counts that run through the stream.
  let turn = run.calls mod run.rooms.len
  inc run.calls
  result = run.inflater.feedInto(src, run.rooms[turn], final)
  run.accepted += result.consumed
  if result.written > 0:
    let before = run.output.len
    run.output.setLen(before + result.written)
    copyMem(addr run.output[before], addr run.rooms[turn][0], result.written)
    copyMem(addr run.rooms[turn][0], addr untouched[0], result.written)
  doAssert result.total == run.output.len, "total is not the sum of written"
  doAssert result.total <= run.limit, "total is over the limit"
  doAssert result.used <= run.accepted, "used is past the input accepted"
  if run.accepted < run.header:
    doAssert result.used == 0, "used moved before the header was accepted"
  else:
    doAssert result.used >= run.header, "used is 0 after the header was accepted"

proc offer(run: var Run, piece: seq[byte], final: bool): FeedResult =
  ## Calls until `piece` is taken or the stream is done. A piece is a copy of its own,
  ## so that the address sanitizer sees a read past it, or one after its calls.
  var taken = 0
  result = FeedResult(state: fsNeedOutput)
  while result.state == fsNeedOutput:
    result = run.step(piece.toOpenArray(taken, piece.high), final)
    taken += result.consumed

proc checkSettled(run: var Run, done: FeedResult) =
  ## Calls after `fsDone` take nothing, write nothing and answer the same.
  for src in [@[], @[0x1F'u8, 0x8B, 8]]:
    for final in [false, true]:
      var room = newRoom(8)
      let again = run.inflater.feedInto(src, room, final)
      doAssert again.state == fsDone and again.consumed == 0 and again.written == 0 and
        again.status == done.status and again.used == done.used and
        again.total == done.total, "a call after fsDone changed something"

proc checkPieces(src: openArray[byte], plan: Plan): InflateStatus =
  let want = decodeWhole(src, plan.format, plan.limit)
  var run = initRun(src, plan)
  var start, turn = 0
  var final = false
  var r = FeedResult(state: fsNeedInput)
  while r.state != fsDone:
    let stop = min(start + plan.pieces[turn mod plan.pieces.len], src.len)
    final = stop == src.len and (start == stop or not plan.finalAlone)
    r = run.offer(src[start ..< stop], final)
    start = stop
    inc turn
  doAssert r.status == want.status,
    "status " & $r.status & ", the whole-buffer call's is " & $want.status
  doAssert run.output == want.data, "bytes differ from the whole-buffer call's"
  doAssert r.used == want.used,
    "used " & $r.used & ", the whole-buffer call's is " & $want.used
  if r.ok:
    doAssert run.accepted == want.used, "isOk after input past the stream's end"
    doAssert final or plan.format == dfRaw, "isOk before final"
  run.checkSettled(r)
  result = r.status

proc checkWrapped(src: openArray[byte], plan: Plan) =
  ## Made-up bytes hardly ever carry a right header or checksum. So for zlib and gzip
  ## `src` is read again as a raw stream inside the format's wrapper, twice over for gzip.
  ## Where it decodes, the trailer is that of its data and whatever followed the stream
  ## follows the last trailer. A cut or damaged one is wrapped whole.
  if plan.format != dfRaw:
    let plain = inflateRaw(src, plan.limit)
    let stop = if plain.ok: plain.used else: src.len
    let raw = src[0 ..< stop]
    let rest = src[stop ..< src.len]
    if plan.format == dfZlib:
      discard checkPieces(zlibWrap(raw, plain.data) & rest, plan)
    else:
      let member = gzipMember(raw, plain.data)
      discard checkPieces(member & member & rest, plan)

proc probePieces*(input: openArray[byte]): InflateStatus {.discardable.} =
  ## Reads the stream in `input` with the cuts its first `HeadSize` bytes ask for
  ## (absent ones count as 0) and gives the status it ended with:
  ##
  ## - byte 0: the format in bits 0 and 1 (raw, zlib, gzip, gzip); bit 2 sends `final`
  ##   alone after the last bytes, not with them
  ## - bytes 1 and 2: the limit plus one, little-endian, so 0 is a limit of -1
  ## - bytes 3 to 6: the sizes of the pieces of input, in turn (`sizeFor`)
  ## - bytes 7 to 10: the sizes of the output room, a new one for each call
  let plan = planOf(input)
  let stream =
    if input.len > HeadSize:
      input[HeadSize .. input.high]
    else:
      @[]
  result = checkPieces(stream, plan)
  checkWrapped(stream, plan)
