## What the probes of `feed` in pieces share: the sizes an input asks for, output room that
## shows a write past its end, and what every call promises.
## Stricter than `feed`'s doc comments: "a byte past written changed" and "asked for room
## with room left".

import std/assertions
import nimDeflate/pieces

const
  Unwritten = 0xA5'u8
  MaxRoom* = 64 * 1024 ## The most room a size asks for.

proc unwrittenBytes(): array[MaxRoom + 1, byte] =
  for b in result.mitems:
    b = Unwritten

let untouched = unwrittenBytes()

proc newRoom*(size: int): seq[byte] =
  ## Room for `size` bytes and one more, which `feedInto` does not offer.
  result = newSeqUninit[byte](size + 1)
  copyMem(addr result[0], addr untouched[0], result.len)

proc renew*(room: var seq[byte], written: int) =
  ## Makes `room` as new after a call that wrote `written` bytes.
  if written > 0:
    copyMem(addr room[0], addr untouched[0], written)

func sizeFor*(b: byte): int =
  ## 0 to 191 as they are, then steps of 1 KiB up to `MaxRoom`.
  if b < 192:
    b.int
  else:
    (b.int - 191) * 1024

func sizesOf*(head: openArray[byte]): array[4, int] =
  [sizeFor(head[0]), sizeFor(head[1]), sizeFor(head[2]), sizeFor(head[3])]

proc checkCall*(r: FeedResult, offeredInput: int, room: openArray[byte]) =
  ## What each call promises that was offered all of `room` but its last byte.
  let offered = room.high
  doAssert r.consumed in 0 .. offeredInput, "consumed is not within the input offered"
  doAssert r.written in 0 .. offered, "written is not within the room offered"
  doAssert equalMem(addr room[r.written], addr untouched[0], room.len - r.written),
    "a byte past written changed"
  case r.state
  of fsNeedInput:
    doAssert r.consumed == offeredInput, "asked for input with bytes left"
  of fsNeedOutput:
    doAssert r.written == offered, "asked for room with room left"
  of fsDone:
    discard

proc feedInto*[S](
    s: var S, src: openArray[byte], room: var seq[byte], final: bool
): FeedResult =
  ## One checked call of `feed` on a `Deflater` or an `Inflater`. Leaves the written bytes
  ## in `room`.
  mixin feed
  if room.high == 0:
    var none: seq[byte] = @[] # no storage at all
    result = s.feed(src, none, final)
  else:
    result = s.feed(src, room.toOpenArray(0, room.high - 1), final)
  checkCall(result, src.len, room)

proc checkSame*(again, done: FeedResult) =
  ## A call after `fsDone` takes nothing, writes nothing and answers as `done` did.
  doAssert again.state == fsDone and again.consumed == 0 and again.written == 0 and
    again.status == done.status and again.used == done.used and again.total == done.total,
    "a call after fsDone changed something"

proc checkSettled*[S](s: var S, done: FeedResult, late: seq[byte]) =
  ## Calls `feed` after `fsDone`, with no input and with `late`.
  for src in [@[], late]:
    for final in [false, true]:
      var room = newRoom(8)
      checkSame(s.feedInto(src, room, final), done)
