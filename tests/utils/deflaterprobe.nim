## Compressing in pieces, cut and flushed where the input says. Without a flush the
## whole-buffer calls judge the bytes. With flushes the same calls with input and output
## uncut do, whose output an `Inflater` reads back at every flush.
## Stricter than `feed`'s doc comments: "asked for room and then wrote nothing", and what
## utils/proberooms.nim names.

import std/[assertions, sequtils]
import nimDeflate/[deflate, deflater, pieces]
import proberooms

const
  HeadSize* = 10 ## The bytes of an input before its parts: see `probeDeflater`.
  FlushHeadSize* = 8 ## The bytes after those, when the input asks for flushes.
  MaxData* = 300_000 ## The most bytes an input stands for: the buffer slides 3 times.
  MaxSlowData* = 140_000
    ## The same at levels 8 and 9: one slide. They search data of few values so long that
    ## `MaxData` bytes would come near the time limit of `nim fuzz`.
  MaxFlushes = 2000
    ## Flushes in one stream. Each ends a block, so that one after every byte of
    ## `MaxData` would take longer than the time limit of `nim fuzz`.
  CutCalls = 20_000
    ## Calls with the sizes an input asks for. Later ones offer `MaxRoom`, so that sizes of
    ## 0 and 1 come to an end.
  BufferSize = 4 * 32768 ## What a `Deflater` holds before it drops input.
  FlushRooms = 4
    ## Where the rooms for `flush` begin in `Run.rooms`, after those for `feed`.
  LastRoom = 8
    ## The one of `MaxRoom` bytes in `Run.rooms`, for the calls after `CutCalls`.
  Marker = [0'u8, 0, 255, 255] ## The end of a flush that had something to write.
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
    rFlush ## a flush had input to write. The three above count only without one
    rSlideAfterFlush ## and the buffer was full for the first time only after it

  FinalWay = enum ## How the caller says that no input follows.
    fwWithLast ## on every call from the first that offers the last bytes
    fwAlone ## on every call after the last bytes were taken
    fwOnce ## as `fwWithLast`, but no more once a call has taken the last bytes
    fwFirst ## on the first call with the last bytes; again, alone, if it left some

  FlushOption = enum
    foAtEnd ## one more flush after all input, right before `final`
    foOnce ## `flush` is called once for each flush, and `feed` writes what is left of it
    foEnding ## `flush` and not `feed` writes the rest once all input and `final` came

  Plan = object ## What the head of an input asks for.
    format: DeflateFormat
    level: int
    way: FinalWay
    pieces, rooms: array[4, int] ## sizes of input and output, each taken in turn
    flushes: bool ## the fields below count
    options: set[FlushOption]
    steps: array[4, int]
      ## from the start to the first flush and from each to the next, in turn; 0 is a
      ## second flush in a row
    flushRooms: array[4, int] ## the output room of each call of `flush`, in turn

  Reference = object ## What a stream must be, however it is cut.
    stream: seq[byte]
    flushEnds: seq[int] ## its length when each flush is through

  Run = object ## One stream on its way through `feed`.
    deflater: Deflater
    plan: Plan
    want: Reference
    rooms: array[9, seq[byte]]
      ## the four for `feed`, the four for `flush` and `LastRoom`, each one byte longer
      ## than what is offered of it
    calls, flushCalls: int ## all calls, and those of `flush` among them
    taken, given: int ## the bytes of input and output so far
    ending: bool ## a call with `final` took the last input
    owed: bool ## the last call asked for room

func stepFor(b: byte): int =
  ## 0 to 191 as they are, then steps of 4 KiB up to 256 KiB: past the `Deflater`'s
  ## buffer, so that a flush can end a block whose start is no longer held.
  if b < 192:
    b.int
  else:
    (b.int - 191) * 4096

func planOf(input: openArray[byte]): Plan =
  var head: array[HeadSize + FlushHeadSize, byte]
  for i in 0 ..< min(input.len, head.len):
    head[i] = input[i]
  const Formats = [dfRaw, dfZlib, dfGzip, dfGzip]
  result = Plan(
    format: Formats[head[0] and 3],
    way: FinalWay((head[0] shr 2) and 3),
    level: head[1].int mod 10,
    pieces: sizesOf(head.toOpenArray(2, 5)),
    rooms: sizesOf(head.toOpenArray(6, 9)),
    flushes: (head[0] and 16) != 0,
    flushRooms: sizesOf(head.toOpenArray(14, 17)),
  )
  for i, step in result.steps.mpairs:
    step = stepFor(head[HeadSize + i])
  if result.flushes:
    for option in FlushOption:
      if (head[0] and (32'u8 shl ord(option))) != 0:
        result.options.incl option

func flushPlaces(plan: Plan, size: int): seq[int] =
  ## How much of `size` bytes of input comes before each flush.
  result = @[]
  if plan.flushes:
    var place = plan.steps[0]
    while place < size and result.len < MaxFlushes:
      result.add place
      place += plan.steps[result.len mod 4]
    if foAtEnd in plan.options:
      result.add size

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

func flushReach(data: openArray[byte], places: openArray[int]): set[Reach] =
  result = {}
  for place in places:
    if place > 0:
      result.incl rFlush
      if place <= BufferSize and data.len > BufferSize:
        result.incl rSlideAfterFlush

proc readBack(reader: var Inflater, bytes, want: openArray[byte], final: bool) =
  ## Decodes `bytes`, all output since the last call, which must give `want`, all input
  ## since then.
  var room = newSeqUninit[byte](want.len + 1) # one more, to see what is too much
  let r = reader.feed(bytes, room, final)
  doAssert r.consumed == bytes.len, "a reader stopped before the end of the output"
  doAssert r.written == want.len,
    "a reader has " & $r.written & " of the " & $want.len & " bytes since the last flush"
  doAssert room.toOpenArray(0, r.written - 1) == want, "a reader has other bytes"
  if final:
    doAssert r.ok, "a reader does not find the stream complete"
  else:
    doAssert r.state == fsNeedInput, "a reader does not wait for more after a flush"

proc compressFlushed(data: seq[byte], places: openArray[int], plan: Plan): Reference =
  ## The stream with a flush at each of `places`, input uncut between them and room to
  ## spare. An `Inflater` reads it as it comes.
  const FlushCost = 16 # more than a block's header and the marker take
  let size = data.len + data.len div 8 + 200 + places.len * FlushCost
  var stream = newSeqUninit[byte](size)
  var packer = initDeflater(plan.format, plan.level)
  var reader = initInflater(plan.format, data.len)
  var ends: seq[int] = @[]
  var taken, given, read = 0

  proc feedTo(stop: int, final: bool) =
    let r =
      packer.feed(data[taken ..< stop], stream.toOpenArray(given, stream.high), final)
    doAssert r.state == (if final: fsDone else: fsNeedInput),
      "asked for room with room to spare"
    given += r.written

  proc flushOnce(hasNews: bool) =
    let r = packer.flush(stream.toOpenArray(given, stream.high))
    doAssert r.state == fsNeedInput, "a flush with room to spare is not through"
    given += r.written
    if hasNews:
      doAssert r.written >= Marker.len and
        stream.toOpenArray(given - Marker.len, given - 1) == Marker,
        "a flush does not end in its marker"
    else:
      doAssert r.written == 0, "a flush with nothing new wrote something"

  for place in places:
    feedTo(place, final = false)
    flushOnce(hasNews = place > taken)
    flushOnce(hasNews = false)
    reader.readBack(
      stream.toOpenArray(read, given - 1), data[taken ..< place], final = false
    )
    ends.add given
    taken = place
    read = given
  feedTo(data.len, final = true)
  reader.readBack(
    stream.toOpenArray(read, given - 1), data[taken ..< data.len], final = true
  )
  stream.setLen(given)
  result = Reference(stream: stream, flushEnds: ends)

proc referenceOf(data: seq[byte], places: openArray[int], plan: Plan): Reference =
  let hasNews = places.anyIt(it > 0)
  if not hasNews:
    result = Reference(stream: compressWhole(data, plan))
  if places.len > 0:
    let flushed = compressFlushed(data, places, plan)
    doAssert hasNews or flushed.stream == result.stream,
      "a flush before any input changed the stream"
    result = flushed

proc initRun(data: seq[byte], places: openArray[int], plan: Plan): Run =
  result = Run(
    deflater: initDeflater(plan.format, plan.level),
    plan: plan,
    want: referenceOf(data, places, plan),
  )
  for i, size in plan.rooms:
    result.rooms[i] = newRoom(size)
  for i, size in plan.flushRooms:
    result.rooms[FlushRooms + i] = newRoom(size)
  result.rooms[LastRoom] = newRoom(MaxRoom)

func judge(run: Run): string =
  ## Whose bytes `run.want` holds, for a message.
  if run.want.flushEnds.len == 0:
    "whole-buffer call's"
  else:
    "uncut stream's with the same flushes"

proc takeOutput(run: var Run, room: var seq[byte], written: int) =
  ## Compares the bytes of one call and makes `room` as new.
  doAssert run.given + written <= run.want.stream.len,
    "more bytes than the " & run.judge
  if written > 0:
    doAssert equalMem(addr room[0], addr run.want.stream[run.given], written),
      "bytes differ from the " & run.judge
    room.renew(written)
    run.given += written

proc account(run: var Run, turn: int, r: FeedResult) =
  ## What must hold from call to call, of `feed` and of `flush`. `turn` is the call's room.
  doAssert run.ending or r.state != fsDone, "done before final"
  doAssert not run.ending or r.state != fsNeedInput, "asked for input after final"
  doAssert r.state != fsDone or r.ok, "a finished stream is not ok"
  doAssert not run.owed or run.rooms[turn].high == 0 or r.written > 0,
    "asked for room and then wrote nothing"
  run.owed = r.state == fsNeedOutput
  run.takeOutput(run.rooms[turn], r.written)
  run.taken += r.consumed
  doAssert r.used == run.taken, "used is not the sum of consumed"
  doAssert r.total == run.given, "total is not the sum of written"

proc step(run: var Run, src: openArray[byte], final: bool): FeedResult =
  ## One call of `feed` with the next room.
  let turn =
    if run.calls < CutCalls:
      (run.calls - run.flushCalls) mod 4
    else:
      LastRoom
  inc run.calls
  result = run.deflater.feedInto(src, run.rooms[turn], final)
  doAssert not run.ending or result.consumed == 0, "took input after final"
  run.ending = run.ending or (final and result.consumed == src.len)
  run.account(turn, result)

proc flushInto(s: var Deflater, room: var seq[byte]): FeedResult =
  ## One checked call of `flush`, as `feedInto` is one of `feed`.
  if room.high == 0:
    var none: seq[byte] = @[] # no storage at all
    result = s.flush(none)
  else:
    result = s.flush(room.toOpenArray(0, room.high - 1))
  checkCall(result, 0, room)

proc flushStep(run: var Run): FeedResult =
  ## One call of `flush` with its next room.
  let turn =
    if run.calls < CutCalls:
      FlushRooms + run.flushCalls mod 4
    else:
      LastRoom
  inc run.calls
  inc run.flushCalls
  result = run.deflater.flushInto(run.rooms[turn])
  run.account(turn, result)

proc flushAt(run: var Run, index: int) =
  ## The flush at place `index`: calls until it is through, or one call and no more.
  var r = run.flushStep()
  while r.state == fsNeedOutput and foOnce notin run.plan.options:
    r = run.flushStep()
  if r.state == fsNeedInput:
    # The bytes were compared, so a reader has all input here, as it has in the reference.
    doAssert run.given == run.want.flushEnds[index],
      "a flush was through too early or late"

proc offer(run: var Run, piece: seq[byte], last, flushNext: bool): FeedResult =
  ## Calls until `piece` is taken or the stream is done. `last` says that no input
  ## follows. With `flushNext` output may still wait then. A piece is a copy of its own,
  ## so that the address sanitizer sees a read past it, or one after its calls.
  const Late = [1'u8, 2, 3] # input that comes after the end was said
  var taken = 0
  var first = true
  var going = true
  result = FeedResult(state: fsNeedOutput)
  while going:
    if run.ending and foEnding in run.plan.options:
      result = run.flushStep()
    else:
      case run.plan.way
      of fwWithLast, fwAlone:
        # They differ in when `last` comes: `checkPieces` sends an empty piece with it
        # for `fwAlone`.
        result = run.step(piece.toOpenArray(taken, piece.high), last)
      of fwOnce, fwFirst:
        if run.ending:
          result = run.step(Late, false)
        else:
          let final = last and (first or run.plan.way == fwOnce)
          result = run.step(piece.toOpenArray(taken, piece.high), final)
    taken += result.consumed
    first = false
    going = result.state == fsNeedOutput and not (flushNext and taken == piece.len)

proc checkFlushSettled(s: var Deflater, done: FeedResult) =
  ## `flush` after `fsDone` writes nothing and answers the same.
  var room = newRoom(8)
  checkSame(s.flushInto(room), done)

proc checkPieces(data: seq[byte], plan: Plan): set[Reach] =
  let places = flushPlaces(plan, data.len)
  var run = initRun(data, places, plan)
  var start, turn, flushed = 0
  var r = FeedResult(state: fsNeedInput)
  while r.state != fsDone:
    let size =
      if run.calls < CutCalls:
        plan.pieces[turn mod 4]
      else:
        MaxRoom
    let bound =
      if flushed < places.len:
        places[flushed]
      else:
        data.len
    let stop = min(start + size, bound)
    let flushNext = flushed < places.len and stop == bound
    # Before a flush an empty piece is left out, so `flush` may be the first call.
    if not flushNext or start < stop:
      let last =
        stop == data.len and not flushNext and (start == stop or plan.way != fwAlone)
      r = run.offer(data[start ..< stop], last, flushNext)
    if flushNext:
      run.flushAt(flushed)
      inc flushed
    start = stop
    inc turn
  doAssert run.given == run.want.stream.len, "fewer bytes than the " & run.judge
  run.deflater.checkSettled(r, late = @[1'u8, 2, 3])
  if plan.flushes:
    run.deflater.checkFlushSettled(r)
  result = flushReach(data, places)
  if result == {}:
    result = reachOf(data, run.want.stream, plan)

proc probeDeflater*(input: openArray[byte]): set[Reach] {.discardable.} =
  ## Compresses the data `input` stands for, with the cuts its first `HeadSize` bytes ask
  ## for (absent ones count as 0), and gives how far it came:
  ##
  ## - byte 0: the format in bits 0 and 1 (raw, zlib, gzip, gzip); how `final` comes in
  ##   bits 2 and 3 (`FinalWay`); bit 4 asks for flushes, and bits 5 to 7 are their
  ##   `FlushOption`s
  ## - byte 1: the level, modulo 10
  ## - bytes 2 to 5: the sizes of the pieces of input, in turn (`sizeFor`)
  ## - bytes 6 to 9: the sizes of the output room, one for each call of `feed`
  ## - with flushes only, `FlushHeadSize` bytes more: 10 to 13, the input before the first
  ##   flush and between one and the next (`stepFor`); 14 to 17, the sizes of the output
  ##   room, one for each call of `flush`
  ## - the rest: the parts of the data (`expand`)
  let plan = planOf(input)
  let head =
    if plan.flushes:
      HeadSize + FlushHeadSize
    else:
      HeadSize
  let data =
    if input.len > head:
      expand(
        input.toOpenArray(head, input.high),
        if plan.level < 8: MaxData else: MaxSlowData,
      )
    else:
      @[]
  result = checkPieces(data, plan)
