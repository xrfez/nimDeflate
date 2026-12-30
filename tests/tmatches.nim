## The match search: lazy and long matches, the steps over noise, the tokens of a block
## found in pieces and the widths of the positions.
##
## Seen to fail:
## Removing match bounds caused index defects. Dropping either lazy-match
## check missed the longer match, and using one search depth erased the
## level difference.
## Shortening a match by one when byte eight differed failed the match length check.
## Keeping full depth failed "eight-byte match at level 6 skips candidate 33".
## Dropping the length check shortened the lazy search after seven bytes.
## Dropping the level check shortened it at level 8. Changing the depth by
## one candidate in either direction failed the bounds at levels 6 and 7.
## Ending the shorter search at level 6 let level 7 reach candidate 65.
## Indexing whole runs at level 3 failed "33 bytes before the end of 65, period 1,
## level 3". Leaving bytes out at level 4 too, in matches of 64 bytes or at period
## 31 failed the same check, as did a period limit of 29. A LongRun of 192 failed
## "33 bytes before the end of 100, period 1, level 2". Indexing one byte less at
## the end of a run failed "32 bytes before the end of 65, period 1, level 2", and
## one more failed for 33 bytes. Without the period limit "period 31, level 2" failed.
## Not writing the back links failed "chain across runs, level 1". A window one
## byte short failed "motif 32768 back, level 1"; one too long raised an index
## defect. Indexing nothing of a run failed "the run goes on in the next block".
## Doing so for wide positions only failed "wide positions changed: run at a block's
## end"; a wide window one byte short failed the same check for "motif behind a run".
## A LongRun of 16 failed to compile.
## Starting steps up to the end of the source instead of the bound failed "text, level
## 1, 97 bytes at a time". The chain gives other tokens with 259 or 507 bytes of
## look-ahead in place of 514, which the test itself asserts.
## Removing `assert bound <= src.len` from `tokenize` raised an IndexDefect where
## "boundPastTheSource" expects the assertion. A chain of 249 literals failed "the
## step must begin with 250 literals".
## Rolling in the middle byte instead of the newest one failed "eight-byte match
## at level 6 skips candidate 33". Skipping the first pending index entry when
## resuming a block failed "text, level 1, 97 bytes at a time".
## At level 1, indexing every byte of a match again failed "level 1 finds the run start",
## as did leaving out the first; leaving out the last, or a `ShortMatch` of 5, failed
## "level 1 indexes other bytes of a match of 5, period 1". At levels 2 and 3, leaving out
## the first byte of a run failed "the first position of a run is indexed, level 2".
## Not seeding the key again behind a match failed "position 112 is linked in the bucket
## of other bytes"; doing so behind a match that ends the source raised an IndexDefect.
## Of the steps over noise: a `MaxStep` of 17 failed "a repeat behind 9005 literals, level
## 1", one more byte every 255 literals "a repeat behind 255 literals, level 1". Not going
## back to single bytes after a match failed "a repeat 200 literals behind a match, level
## 1". Leaving the bytes stepped over out of the index failed "bytes stepped over are not
## indexed, level 1". Indexing the whole of a step that the block's end cuts failed "bytes
## behind the block's last token are indexed", and not cutting it "the step runs over the
## block's end". Ending a step at `bound` failed "noise, level 1, 97 bytes at a time", as
## did counting the literals anew in each call; without `src.len` as its limit it raised an
## IndexDefect.
## A `ShortInput` of 65,538 did not compile: "ShortInput - 2 <= high(uint16).int". Without
## that check 65,539 failed "a position wrapped: 65539 bytes, level 1, a match from 1 back"
## in debug, release and danger builds alike, since a conversion to `uint16` is never
## checked. At 65,538 only the last entry wraps, which no search reads.
## Emptying the bit writer at a block's end failed "shorter lazy search changes raw size at
## level 6"; leaving out `w = bits` in `writeTokens` failed "isTooLong at size 197".

import std/[algorithm, assertions, importutils, sequtils, strutils]
import nimDeflate
from nimDeflate/deflate {.all.} import encodeBlocks
from nimDeflate/private/deflatekernel {.all.} import
  BlockTokens, History, LenBase, LongRun, Tokens, bucket, initHistory, initTokens,
  longest, tokenize
import utils/[bytefixtures, deflatecheck, longruns]

proc buriedMatch(): seq[byte] =
  # 140 copies of each triple sit in front of the earlier run. Level 6 stops
  # after 128 candidates, so only level 9 reaches the copy.
  const
    span = 24
    decoys = 140
  for i in 0 ..< span:
    result.add byte(i)
  for t in 0 ..< span - 2:
    for k in 0 ..< decoys:
      result.add byte(t)
      result.add byte(t + 1)
      result.add byte(t + 2)
      result.add 255
  for i in 0 ..< span:
    result.add byte(i)

proc lazyChain(length, rank: int): (seq[byte], int) =
  const Target = "abcdefghijklmnopqrstuvwxyz012345"
  # At the final copy, the first search finds only the short prefix. One byte
  # later, its "bcd" and the decoys precede the long match in the hash chain.
  let prefix =
    Target[1 ..^ 1] & "!" & repeat("bcd?", rank - 2) & Target[0 ..< length] & "#"
  var data: seq[byte] = @[]
  for c in prefix & Target:
    data.add byte(c)
  result = (data, prefix.len)

proc checkLazyDepth() =
  for (length, level, rank, waits, message) in [
    (7, 6, 33, true, "seven-byte match keeps full lazy depth"),
    (8, 6, 32, true, "level 6 lazy search reaches candidate 32"),
    (8, 6, 33, false, "eight-byte match at level 6 skips candidate 33"),
    (8, 7, 64, true, "level 7 lazy search reaches candidate 64"),
    (8, 7, 65, false, "level 7 lazy search skips candidate 65"),
    (8, 8, 257, true, "level 8 keeps full lazy depth"),
  ]:
    let (data, start) = lazyChain(length, rank)
    var h = initHistory[int32](data.len, level)
    let tokens = h.tokenBlock(data, start, level)
    privateAccess(typeof(tokens))
    privateAccess(typeof(tokens.items[0]))
    doAssert (tokens.items[0].symbol == uint16('a')) == waits, message

  for (level, rank, size) in [(6, 33, 47), (7, 65, 48)]:
    let (data, _) = lazyChain(8, rank)
    let raw = deflateRaw(data, level)
    doAssert raw.len == size, "shorter lazy search changes raw size at level " & $level
    let wrapped = check(data, level)
    checkRaw(data, wrapped, level)
    checkAppends(addDeflate, wrapped, data, level)
    let member = gzip(data, level)
    doAssert member[10 ..< member.len - 8] == raw,
      "gzip payload differs from deflateRaw"
    checkAppends(addGzip, member, data, level)

proc checkMatches() =
  block eighthByteMismatch:
    var data: seq[byte] = @[]
    for c in "abcdefghabcdefgX":
      data.add c.byte
    var h = initHistory[int32](data.len, 6)
    let found = h.longest(data, 8, 1)
    privateAccess(typeof(found))
    doAssert found.length == 7, "a difference in byte eight leaves seven matching bytes"

  block lazy:
    # The last "abc" can match three bytes immediately, or wait one byte
    # and match all of "bcdefghijklmnop".
    var data: seq[byte] = @[]
    for c in "abc!bcdefghijklmnop?abcdefghijklmnop":
      data.add c.byte
    doAssert check(data, 6).len < check(data, 1).len, "missed lazy match"

  block searchDepth:
    let data = buriedMatch()
    let shallow = check(data, 1)
    let deep = check(data, 9)
    doAssert shallow.len - deep.len >= 8,
      "level 9 (" & $deep.len & ") was not smaller than level 1 (" & $shallow.len & ")"

  block history:
    let prefix = noise(65535)
    let suffix = prefix[^32768 .. ^1]
    let repeated = prefix & suffix
    doAssert check(repeated, 6).len < 67000, "lost full-window match"
    let expired = prefix & @[0'u8] & suffix
    discard check(expired, 6)

proc lastMatch(data: seq[byte], level: int): (int, int) =
  ## Length and distance of the match that ends `data`, (1, 0) for a literal.
  result = (1, 0)
  var h = initHistory[int32](data.len, level)
  var start = 0
  while start < data.len:
    let tokens = h.tokenBlock(data, start, level)
    privateAccess(typeof(tokens))
    let last = tokens.items[^1]
    privateAccess(typeof(last))
    result =
      if last.distance == 0:
        (1, 0)
      else:
        (LenBase[last.symbol.int - 257] + last.lengthExtra.int, last.distance.int)
    start = tokens.stop

proc linked(h: History[int32], data: seq[byte]): seq[int] =
  ## The indexed positions in order, each found in the bucket of its own three bytes.
  ## `data` is shorter than the ring, so no slot holds an old link.
  privateAccess(typeof(h))
  for hash, head in h.heads:
    var pos = head.int - 1
    while pos >= 0:
      let key =
        (data[pos].uint32 shl 16) or (data[pos + 1].uint32 shl 8) or data[pos + 2].uint32
      doAssert bucket(key) == hash,
        "position " & $pos & " is linked in the bucket of other bytes"
      result.add pos
      pos = h.previous[pos and (h.previous.len - 1)].int - 1
  result.sort()

proc checkLongMatches() =
  block firstAndLastPositionsOfARun:
    # A pattern of `period` bytes goes on for `length` more, one match. Then come
    # the last bytes of that run again, with the byte that followed it. All of
    # them match only where the run was indexed that far back.
    for (length, period, whole) in [
      (LongRun, 1, true),
      (LongRun + 1, 1, false),
      (100, 1, false),
      (258, 1, false),
      (LongRun + 1, 30, false),
      (LongRun + 1, 31, true),
    ]:
      var run = noise(period)
      for i in 0 ..< length:
        run.add run[i]
      run.add 1'u8
      for back in [32, 33]:
        let data = run & run[^(back + 1) .. ^1]
        for level in 2 .. 9:
          var h = initHistory[int32](data.len, level)
          discard h.tokenBlock(data.toOpenArray(0, run.high), 0, level)
          if level <= 3 and not whole:
            privateAccess(typeof(h))
            doAssert int32(period + 1) in h.heads,
              "the first position of a run is indexed, level " & $level
          let found = h.longest(data, run.len, 1000)
          privateAccess(typeof(found))
          let leftOut = level <= 3 and not whole and back > 32
          doAssert (found.length == back + 1) == not leftOut,
            $back & " bytes before the end of " & $length & ", period " & $period &
              ", level " & $level & ": " & $found.length

  block runStartChangesTheDistance:
    let pattern = "abcdefghijklmnopqrst"
    let text = pattern.repeat(6) & "!" & pattern.repeat(3)
    let data = @(text.toOpenArrayByte(0, text.high))
    for level in 1 .. 3:
      doAssert lastMatch(data, level) == (60, 101),
        "level " & $level & " finds the run start"

  block linksBehindRuns:
    # The key rolls from byte to byte, and starts anew behind the part of a run that is
    # left out. The data is shorter than the ring, so no slot holds an old link.
    let data = noise(7).cycle(15) & noise(40)
    for level in 1 .. 3:
      var h = initHistory[int32](data.len, level)
      discard h.tokenBlock(data, 0, level)
      let links = h.linked(data).len
      doAssert links in 32 .. data.len - 32, "the run is left out in part: " & $links

  block levelOneKeepsBothEndsOfAMatch:
    # Far back or as a run, a match longer than four bytes leaves out all but two.
    for length in [3, 4, 5, 6, 64, 65, 258]:
      for period in [1, 200]:
        let front = noise(period)
        let data = front & front.cycle(258)[0 ..< length] & noise(300 + 40)[300 .. ^1]
        var h = initHistory[int32](data.len, 1)
        let tokens = h.tokenBlock(data, 0, 1)
        privateAccess(Tokens)
        privateAccess(typeof(tokens.items[0]))
        doAssert tokens.items.countIt(it.distance != 0) == 1, "one match is meant"
        var want = toSeq(0 ..< data.len - 2)
        if length > 4:
          want.delete(period + 1 .. period + length - 2)
        # The search indexes what lies before it, so the last triple is still to come.
        doAssert h.linked(data) == want,
          "level 1 indexes other bytes of a match of " & $length & ", period " & $period

  block repeatedRecordsAreIndexed:
    # The record comes back twice, then a piece of its middle: the search must find
    # the second copy, so the inside of a match far back is not left out. Level 1
    # leaves it out and finds the first, which are literals.
    let record = noise(250)
    let data = record & @[1'u8] & record & @[2'u8] & record[100 ..< 120]
    for level in 1 .. 9:
      let distance = if level == 1: 402 else: 151
      doAssert lastMatch(data, level) == (20, distance), "record, level " & $level

  block matchesBehindRuns:
    for level in 1 .. 9:
      for distance in [Window - 1, Window, Window + 1]:
        let data = motifAfterRun(distance)
        let want =
          if distance <= Window:
            (MotifSize, distance)
          else:
            (1, 0)
        doAssert lastMatch(data, level) == want,
          "motif " & $distance & " back, level " & $level
        discard check(data, level)

      let chain = chainAcrossRuns()
      doAssert lastMatch(chain, level) == (MotifSize, 3 * 7000 + MotifSize + 4 + 3),
        "chain across runs, level " & $level
      discard check(chain, level)

proc searchFrom(place: int): int =
  ## Where levels 1 to 3 search first from `place` on, when nothing before it matches:
  ## each 256 literals make the step one byte longer, up to 16.
  result = 0
  while result < place:
    result += 1 + min((result + 1) div 256, 16)

proc checkNoiseSteps() =
  block theSearchStepsOverNoise:
    # A repeat is found where the next search falls into it. From level 4 on that is
    # its first byte.
    for place in [100, 254, 255, 256, 257, 512, 1001, 3999, 4096, 4100, 9005]:
      let front = uniqueTriples(place)
      let data = front & front[50 ..< 90]
      for level in [1, 2, 3, 4, 9]:
        let missed =
          if level <= 3:
            searchFrom(place) - place
          else:
            0
        doAssert missed in 0 .. 16
        doAssert lastMatch(data, level) == (40 - missed, place - 50),
          "a repeat behind " & $place & " literals, level " & $level
        discard check(data, level)

  block aMatchEndsTheSteps:
    let once = uniqueTriples(5200)
    let data =
      once[0 ..< 5000] & once[100 ..< 200] & once[5000 ..< 5200] & once[303 ..< 343]
    for level in 1 .. 3:
      doAssert lastMatch(data, level) == (40, 4997),
        "a repeat 200 literals behind a match, level " & $level

  block bytesSteppedOverAreIndexed:
    let data = uniqueTriples(6000)
    for level in 1 .. 3:
      var h = initHistory[int32](data.len, level)
      discard h.tokenBlock(data, 0, level)
      privateAccess(typeof(h))
      doAssert h.indexed > data.len - 20
      doAssert h.linked(data) == toSeq(0 ..< h.indexed),
        "bytes stepped over are not indexed, level " & $level

  block theBlockEndsInsideAStep:
    # The next block begins with a search, and finds all of a repeat.
    doAssert searchFrom(BlockTokens) > BlockTokens,
      "a step over the block's end is meant"
    let front = uniqueTriples(BlockTokens)
    let data = front & front[50 ..< 90]
    for level in 1 .. 3:
      var h = initHistory[int32](data.len, level)
      let tokens = h.tokenBlock(data, 0, level)
      privateAccess(typeof(h))
      doAssert tokens.stop == BlockTokens, "the step runs over the block's end"
      doAssert h.indexed <= tokens.stop,
        "bytes behind the block's last token are indexed"
      doAssert lastMatch(data, level) == (40, BlockTokens - 50),
        "a repeat at the start of a block, level " & $level

proc checkRunOverBlockEnd() =
  for level in 1 .. 9:
    let (data, stop) = runAtBlockEnd(level)
    var h = initHistory[int32](data.len, level)
    let first = h.tokenBlock(data, 0, level)
    privateAccess(typeof(first))
    let next = h.longest(data, first.stop, 1)
    privateAccess(typeof(next))
    doAssert first.stop == stop, "the run must end the block, level " & $level
    doAssert (next.length, next.distance) == (258, 1),
      "the run goes on in the next block, level " & $level
    doAssert lastMatch(data, level) == (MotifSize, 1001 + MotifSize),
      "motif in the next block, level " & $level
    discard check(data, level)

proc blocksInPieces(data: seq[byte], level, first, growth, ahead: int): seq[Tokens] =
  ## The tokens of each block, when `first` bytes are visible in the first call and
  ## `growth` more in each later one. No step starts with fewer than `ahead` bytes
  ## visible, until all are.
  var h = initHistory[int32](data.len, level)
  var tokens = initTokens(0, data.len)
  var visible = min(first, data.len)
  var ended = false
  while not ended:
    let bound =
      if visible == data.len:
        data.len
      else:
        visible - ahead + 1
    h.tokenize(tokens, data.toOpenArray(0, visible - 1), bound, level)
    ended = tokens.stop == data.len
    privateAccess(Tokens)
    if ended or tokens.items.len >= BlockTokens:
      result.add tokens
      tokens = initTokens(tokens.stop, data.len - tokens.stop)
    else:
      doAssert visible < data.len, "the block neither ended nor filled up"
      visible = min(visible + growth, data.len)

proc checkPieces() =
  block sameTokensInPieces:
    let inputs = [
      ("text", pages(90_000)),
      ("noise", noise(40_000)),
      ("noise with repeats", noiseWithRepeats(40_000)),
      ("mixed", pages(20_000) & noise(20_000) & newSeq[byte](20_000)),
      ("run at a block's end", runAtBlockEnd(level = 1).data),
      ("motif behind a run", motifAfterRun(Window)),
    ]
    for (name, data) in inputs:
      for level in 1 .. 9:
        let whole = blocksInPieces(data, level, data.len, 0, 0)
        for growth in [97, 9973]:
          doAssert blocksInPieces(data, level, 1, growth, 514) == whole,
            name & ", level " & $level & ", " & $growth & " bytes at a time"

  when compileOption("assertions"):
    block boundPastTheSource:
      let data = noise(100)
      var h = initHistory[int32](data.len, 6)
      var tokens = initTokens(0, data.len)
      doAssertRaises AssertionDefect:
        h.tokenize(tokens, data, data.len + 1, 6)

  block chainIsOneStep:
    # The bound lets a single step start, at the first byte of the target.
    let data = chainOfMatches(250)
    let target = data.len - (250 + 258 + 40)
    var h = initHistory[int32](data.len, 9)
    var tokens = initTokens(0, data.len)
    h.tokenize(tokens, data, target, 9)
    doAssert tokens.stop == target, "a step runs into the target"
    privateAccess(Tokens)
    let before = tokens.items.len
    h.tokenize(tokens, data, target + 1, 9)
    privateAccess(typeof(tokens.items[0]))
    let step = tokens.items[before .. ^1]
    doAssert step.len == 251 and step[0 ..< 250].allIt(it.distance == 0),
      "the step must begin with 250 literals: " & $step.len & " tokens"
    doAssert step[250].distance != 0 and tokens.stop == target + 250 + 258,
      "the step must end in a match of 258"

  block chainNeedsTheLookAhead:
    # A longer chain does not fit into the window: its furthest source is 32,634
    # bytes back. Its last search ends 250 + 258 bytes from the start of the step.
    let data = chainOfMatches(250)
    for level in 4 .. 9:
      let whole = blocksInPieces(data, level, data.len, 0, 0)
      doAssert blocksInPieces(data, level, 1, 1, 514) == whole,
        "chain with 514 bytes ahead, level " & $level
    let whole = blocksInPieces(data, 9, data.len, 0, 0)
    doAssert blocksInPieces(data, 9, 1, 1, 508) == whole, "chain with 508 bytes ahead"
    for ahead in [259, 507]:
      doAssert blocksInPieces(data, 9, 1, 1, ahead) != whole,
        "chain with " & $ahead & " bytes ahead gave the same tokens"

proc checkWideRuns() =
  for (name, data) in [
    ("run at a block's end", runAtBlockEnd(level = 1).data),
    ("motif behind a run", motifAfterRun(Window)),
  ]:
    var packed: seq[byte] = @[]
    encodeBlocks[int, seq[byte]](packed, data, 1)
    doAssert packed == deflateRaw(data, 1), "wide positions changed: " & name

proc endsInMatch(front: seq[byte], size, length, distance: int): seq[byte] =
  ## The end of `front` and a repeat of `length` bytes from `distance` back, `size` in all.
  result = front[^(size - length) .. ^1]
  # An earlier repeat, so that levels 1 to 3 search at every byte again. Its length keeps
  # the last block from going out stored, which would hide a match that is missed.
  for i in 0 ..< 2000:
    result[size - 2200 + i] = result[size - 7200 + i]
  result.setLen(size)
  for i in size - length ..< size:
    result[i] = result[i - distance]

proc checkPositionWidths() =
  let front = uniqueTriples(65_539)
  for size in 65_535 .. 65_539:
    for level in [1, 3, 6, 9]:
      # The last position that can start a match is three bytes before the end. From
      # level 4 on a match from as far back as 32,768 has at least four bytes.
      let farLength = if level <= 3: 3 else: 4
      for (length, distance) in [(3, 1), (farLength, Window)]:
        let data = front.endsInMatch(size, length, distance)
        let label =
          $size & " bytes, level " & $level & ", a match from " & $distance & " back"
        doAssert lastMatch(data, level) == (length, distance), label
        let expected = streamWith[int32](data, level)
        doAssert deflateRaw(data, level) == expected, "a position wrapped: " & label
        doAssert streamWith[int](data, level) == expected, "64-bit positions: " & label
        # 16 bits are enough for one byte more than the calls give them.
        if size <= 65_537:
          doAssert streamWith[uint16](data, level) == expected,
            "16-bit positions: " & label

proc main() =
  checkLazyDepth()
  checkMatches()
  checkLongMatches()
  checkNoiseSteps()
  checkRunOverBlockEnd()
  checkPieces()
  checkWideRuns()
  checkPositionWidths()

when isMainModule:
  main()
