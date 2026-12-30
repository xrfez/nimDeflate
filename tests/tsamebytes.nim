## The compressed bytes are the same on every system and in every build. Each build
## compares what it writes with the CRC-32 numbers below, so two that differ cannot
## both pass.
##
## Changes that were seen to fail, in src/nimDeflate/private/deflatekernel.nim: a `LongRun`
## of 192 changed levels 2 and 3, a `ShortMatch` of 5 level 1 and the `Deflater` there, and
## a `MaxStep` of 17 levels 1 to 3 and the `Deflater`. One changed byte of the data failed
## "the test's own data differs". With no block given the fixed codes, "short" failed (and
## no other input here does that alone).

import nimDeflate
import nimDeflate/crc32

const
  DataCrc = 1510682379'u32
  RawCrc: array[0 .. 9, uint32] = [
    2360570842'u32, 238804828'u32, 2449475408'u32, 3128212278'u32, 3813134017'u32,
    3612085686'u32, 3023355164'u32, 4112375800'u32, 423131137'u32, 1155807159'u32,
  ]
  ZlibCrc = 3316829442'u32 # level 6
  GzipCrc = 51114735'u32 # level 6
  Words = ["a", "of", "the", "map", "tile", "row", "block", "value", "stream", "height"]

var state = 1'u32

proc next(below: int): int =
  ## A xorshift generator: the same numbers everywhere.
  state = state xor (state shl 13)
  state = state xor (state shr 17)
  state = state xor (state shl 5)
  result = int(state mod uint32(below))

proc sample(): seq[byte] =
  # Text.
  while result.len < 60_000:
    for c in Words[next(Words.len)]:
      result.add byte(c)
    result.add byte(if next(12) == 0: '\n' else: ' ')
  # Noise, then the same again: matches a whole window back.
  let noise = result.len
  for _ in 1 .. 32768:
    result.add byte(next(256))
  for i in noise ..< noise + 32768:
    result.add result[i]
  # Runs of eight short patterns, which come back again and again.
  let runs = result.len
  while result.len < runs + 60_000:
    let pattern = next(8)
    for i in 0 ..< 1 + next(600):
      result.add byte(pattern * 16 + i mod (pattern + 1))
  # Two letters: hash chains longer than the deepest search.
  for _ in 1 .. 20_000:
    result.add byte('a') + byte(next(2))
  # A table of numbers.
  for row in 0 ..< 4000:
    for c in $row & "," & $(row * 37 mod 1000) & "," & $next(100_000) & "\n":
      result.add byte(c)
  # Pixel rows: a slope with a little noise.
  for y in 0 ..< 80:
    for x in 0 ..< 1024:
      result.add byte((x div 5 + y * 3 + next(3)) and 255)

var wrong = ""

proc check(what: string, stream: openArray[byte], expected: uint32) =
  let found = crc32(stream)
  if found != expected:
    wrong.add "\n  " & what & ": got " & $found & "'u32"

proc inPieces(data: openArray[byte], level: int): seq[byte] =
  ## The raw stream of a `Deflater` fed and drained in pieces of odd sizes.
  var s = initDeflater(dfRaw, level)
  var dst: array[1013, byte]
  var pos = 0
  var state = fsNeedInput
  while state != fsDone:
    let stop = min(pos + 4099, data.len)
    let r = s.feed(data.toOpenArray(pos, stop - 1), dst, final = stop == data.len)
    result.add dst.toOpenArray(0, r.written - 1)
    pos += r.consumed
    state = r.state

let data = sample()
doAssert crc32(data) == DataCrc,
  "the test's own data differs: got " & $crc32(data) & "'u32"

for level in 0 .. 9:
  check("level " & $level, deflateRaw(data, level), RawCrc[level])
check("level 6, zlib", deflate(data, 6), ZlibCrc)
check("level 6, gzip", gzip(data, 6), GzipCrc)
# Too short for a block with its own codes to pay: a fixed block.
const Short = "a tile of the map, a tile of the row"
check("short", deflateRaw(Short.toOpenArrayByte(0, Short.high), 6), 2890123281'u32)
for level in [1, 9]:
  check("level " & $level & ", Deflater", inPieces(data, level), RawCrc[level])

doAssert wrong.len == 0,
  "the compressor's bytes changed; if that was meant, put the new numbers here and a " &
    "line in CHANGELOG.md; if only some builds fail, those builds differ: do not " &
    "change the numbers" & wrong
