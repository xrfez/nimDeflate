## Compressing in pieces, cut where the input says, judged by the whole-buffer calls.
## Stricter than `feed`'s doc comments: "asked for room and then wrote nothing".

import std/assertions
import nimDeflate/[deflate, deflater, pieces]

const
  HeadSize* = 10 ## The bytes of an input before its parts: see `probeDeflater`.
  MaxData* = 300_000 ## The most bytes an input stands for: the buffer slides twice.
  MaxSlowData* = 140_000
    ## The same at levels 8 and 9: one slide. They search data of few values so long that
    ## `MaxData` bytes would come near the time limit of `nim fuzz`.
  Unwritten = 0xA5'u8
  MaxRoom = 64 * 1024
  CutCalls = 20_000
    ## Calls with the sizes an input asks for. Later ones offer `MaxRoom`, so that sizes of
    ## 0 and 1 come to an end.
  BufferSize = 4 * 32768 ## What a `Deflater` holds before it drops input.
  Sizes = [
    40, 64, 65, 96, 130, 257, 258, 259, 260, 512, 513, 514, 515, 1000, 4096, 5000, 8000,
    16383, 16384, 16641, 20_000, 32767, 32768, 32769, 40_000, 65534, 65535, 65536,
    98304, 131071, 131072, 131073,
  ] ## of a part, beyond the 32 smallest
  Distances = [
    255, 256, 257, 258, 259, 1000, 4095, 4096, 4097, 16384, 24577, 32510, 32766, 32767,
    32768, 32769,
  ] ## of a copy, beyond the 128 nearest

type
  Reach* = enum ## How far into the compressor an input came.
    rSecondBlock
    rSlide ## more input than the buffer holds
    rStored ## the first block is stored, at a level that searches for matches

  FinalWay = enum ## How the caller says that no input follows.
    fwWithLast ## on every call from the first that offers the last bytes
    fwAlone ## on every call after the last bytes were taken
    fwOnce ## as `fwWithLast`, but no more once a call has taken the last bytes
    fwFirst ## on the first call with the last bytes; again, alone, if it left some

  Plan = object ## What the head of an input asks for.
    format: DeflateFormat
    level: int
    way: FinalWay
    pieces, rooms: array[4, int] ## sizes of input and output, each taken in turn

  Run = object ## One stream on its way through `feed`.
    deflater: Deflater
    way: FinalWay
    want: seq[byte] ## the stream of the whole-buffer call
    rooms: array[5, seq[byte]]
      ## the four of the plan and one of `MaxRoom`, each one byte longer than what is
      ## offered of it
    calls: int
    taken, given: int ## the bytes of input and output so far
    ending: bool ## a call with `final` took the last input
    owed: bool ## the last call asked for room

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
  [sizeFor(head[0]), sizeFor(head[1]), sizeFor(head[2]), sizeFor(head[3])]

func planOf(input: openArray[byte]): Plan =
  var head: array[HeadSize, byte]
  for i in 0 ..< min(input.len, HeadSize):
    head[i] = input[i]
  const Formats = [dfRaw, dfZlib, dfGzip, dfGzip]
  result = Plan(
    format: Formats[head[0] and 3],
    way: FinalWay((head[0] shr 2) and 3),
    level: head[1].int mod 10,
    pieces: sizesOf(head.toOpenArray(2, 5)),
    rooms: sizesOf(head.toOpenArray(6, 9)),
  )

func nextNoise(state: var uint32): byte =
  state = state xor (state shl 13)
  state = state xor (state shr 17)
  state = state xor (state shl 5)
  result = byte(state shr 24)

proc addCopy(data: var seq[byte], size, distance: int) =
  ## Repeats what is `distance` back, or all of `data` when that is shorter. Zeros when
  ## there is none.
  let start = data.len
  let back = min(distance, start)
  data.setLen(start + size)
  for i in start ..< data.len:
    data[i] = data[i - back]

proc expand*(parts: openArray[byte], limit = MaxData): seq[byte] =
  ## The data that `parts` stand for, at most `limit` bytes. The low two bits of a
  ## part's first byte are its kind, the others its size: 1 to 32, then `Sizes`.
  ##
  ## - 0: that many of the bytes that follow, as they are
  ## - 1: a copy. The next byte is its distance: 1 to 128, then `Distances` over and over
  ## - 2: noise, which comes out stored
  ## - 3: noise of few values, for many short matches. The next byte says how few: 1 to 16
  result = @[]
  var noise = 0x2545F491'u32
  var pos = 0

  proc next(parts: openArray[byte]): int =
    ## The next byte, 0 past the end.
    result = 0
    if pos < parts.len:
      result = parts[pos].int
      inc pos

  while pos < parts.len and result.len < limit:
    let first = parts.next
    let shape = first shr 2
    let wanted =
      if shape < 32:
        shape + 1
      else:
        Sizes[shape - 32]
    let size = min(wanted, limit - result.len)
    case first and 3
    of 0:
      let there = min(size, parts.len - pos)
      result.add parts.toOpenArray(pos, pos + there - 1)
      pos += there
    of 1:
      let far = parts.next
      let distance =
        if far < 128:
          far + 1
        else:
          Distances[(far - 128) mod Distances.len]
      result.addCopy(size, distance)
    of 2:
      for _ in 1 .. size:
        result.add nextNoise(noise)
    else:
      let values = byte(parts.next mod 16 + 1)
      for _ in 1 .. size:
        result.add nextNoise(noise) mod values

proc compressWhole(data: openArray[byte], plan: Plan): seq[byte] =
  case plan.format
  of dfRaw:
    deflateRaw(data, plan.level)
  of dfZlib:
    deflate(data, plan.level)
  of dfGzip:
    gzip(data, plan.level)

func reachOf(data, stream: openArray[byte], plan: Plan): set[Reach] =
  ## Reads the three bits in front of the first block of `stream`.
  const HeaderSizes: array[DeflateFormat, int] = [dfRaw: 0, dfZlib: 2, dfGzip: 10]
  let start = stream[HeaderSizes[plan.format]]
  result = {}
  if (start and 1) == 0:
    result.incl rSecondBlock
  if data.len > BufferSize:
    result.incl rSlide
  if plan.level != 0 and (start and 6) == 0:
    result.incl rStored

proc feedInto(
    s: var Deflater, src: openArray[byte], room: var seq[byte], final: bool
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
    doAssert result.consumed == src.len, "asked for input with bytes left"
  of fsNeedOutput:
    doAssert result.written == offered, "asked for room with room left"
  of fsDone:
    doAssert result.ok, "a finished stream is not ok"

proc initRun(data: openArray[byte], plan: Plan): Run =
  result = Run(
    deflater: initDeflater(plan.format, plan.level),
    way: plan.way,
    want: compressWhole(data, plan),
  )
  for i, size in plan.rooms:
    result.rooms[i] = newRoom(size)
  result.rooms[4] = newRoom(MaxRoom)

proc takeOutput(run: var Run, room: var seq[byte], written: int) =
  ## Compares the bytes of one call and makes `room` as new.
  doAssert run.given + written <= run.want.len,
    "more bytes than the whole-buffer call's"
  if written > 0:
    doAssert equalMem(addr room[0], addr run.want[run.given], written),
      "bytes differ from the whole-buffer call's"
    copyMem(addr room[0], addr untouched[0], written)
    run.given += written

proc step(run: var Run, src: openArray[byte], final: bool): FeedResult =
  ## One call with the next room, and what must hold from call to call.
  let turn =
    if run.calls < CutCalls:
      run.calls mod 4
    else:
      4
  inc run.calls
  let offered = run.rooms[turn].high
  result = run.deflater.feedInto(src, run.rooms[turn], final)
  doAssert not run.ending or result.consumed == 0, "took input after final"
  run.ending = run.ending or (final and result.consumed == src.len)
  doAssert run.ending or result.state != fsDone, "done before final"
  doAssert not run.ending or result.state != fsNeedInput, "asked for input after final"
  doAssert not run.owed or offered == 0 or result.written > 0,
    "asked for room and then wrote nothing"
  run.owed = result.state == fsNeedOutput
  run.takeOutput(run.rooms[turn], result.written)
  run.taken += result.consumed
  doAssert result.used == run.taken, "used is not the sum of consumed"
  doAssert result.total == run.given, "total is not the sum of written"

proc offer(run: var Run, piece: seq[byte], last: bool): FeedResult =
  ## Calls until `piece` is taken or the stream is done. `last` says that no input
  ## follows. A piece is a copy of its own, so that the address sanitizer sees a read
  ## past it, or one after its calls.
  const Late = [1'u8, 2, 3] # input that comes after the end was said
  var taken = 0
  var first = true
  result = FeedResult(state: fsNeedOutput)
  while result.state == fsNeedOutput:
    case run.way
    of fwWithLast, fwAlone:
      result = run.step(piece.toOpenArray(taken, piece.high), last)
    of fwOnce, fwFirst:
      if run.ending:
        result = run.step(Late, false)
      else:
        let final = last and (first or run.way == fwOnce)
        result = run.step(piece.toOpenArray(taken, piece.high), final)
    taken += result.consumed
    first = false

proc checkSettled(run: var Run, done: FeedResult) =
  ## Calls after `fsDone` take nothing, write nothing and answer the same.
  for src in [@[], @[1'u8, 2, 3]]:
    for final in [false, true]:
      var room = newRoom(8)
      let again = run.deflater.feedInto(src, room, final)
      doAssert again.state == fsDone and again.consumed == 0 and again.written == 0 and
        again.used == done.used and again.total == done.total,
        "a call after fsDone changed something"

proc checkPieces(data: openArray[byte], plan: Plan): set[Reach] =
  var run = initRun(data, plan)
  var start, turn = 0
  var r = FeedResult(state: fsNeedInput)
  while r.state != fsDone:
    let size =
      if run.calls < CutCalls:
        plan.pieces[turn mod 4]
      else:
        MaxRoom
    let stop = min(start + size, data.len)
    let last = stop == data.len and (start == stop or plan.way != fwAlone)
    r = run.offer(data[start ..< stop], last)
    start = stop
    inc turn
  doAssert run.given == run.want.len, "fewer bytes than the whole-buffer call's"
  run.checkSettled(r)
  result = reachOf(data, run.want, plan)

proc probeDeflater*(input: openArray[byte]): set[Reach] {.discardable.} =
  ## Compresses the data `input` stands for, with the cuts its first `HeadSize` bytes ask
  ## for (absent ones count as 0), and gives how far it came:
  ##
  ## - byte 0: the format in bits 0 and 1 (raw, zlib, gzip, gzip); how `final` comes in
  ##   bits 2 and 3 (`FinalWay`)
  ## - byte 1: the level, modulo 10
  ## - bytes 2 to 5: the sizes of the pieces of input, in turn (`sizeFor`)
  ## - bytes 6 to 9: the sizes of the output room, one for each call
  ## - the rest: the parts of the data (`expand`)
  let plan = planOf(input)
  let data =
    if input.len > HeadSize:
      expand(
        input.toOpenArray(HeadSize, input.high),
        if plan.level < 8: MaxData else: MaxSlowData,
      )
    else:
      @[]
  result = checkPieces(data, plan)
