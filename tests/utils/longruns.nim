## Inputs whose long runs leave most positions out of the search tables at levels 1
## to 3. `tmatches` checks the matches found behind the runs, `tzlib` the streams.

import std/[importutils, random]
from nimDeflate/private/deflatekernel import
  History, Tokens, initHistory, initTokens, tokenize

const
  Window* = 32768 ## farthest distance of a match
  MotifSize* = 40 ## bytes in the motif that comes back behind the runs

proc tokenBlock*[T](
    h: var History[T], src: openArray[byte], start, level: int
): Tokens =
  ## The tokens of the block that begins at `start`, found in one call.
  result = initTokens(start, src.len - start)
  h.tokenize(result, src, src.len, level)

proc randomBytes(count, seed: int): seq[byte] =
  # Never zero, so that nothing here matches the runs of zeros.
  var rng = initRand(seed)
  result = newSeq[byte](count)
  for b in result.mitems:
    b = byte(1 + rng.rand(254))

proc motifAfterRun*(distance: int): seq[byte] =
  ## Ends with `MotifSize` bytes that repeat those `distance` back, with zeros in
  ## between. The random bytes in front fill the ring of back links once, so that
  ## every position the run leaves out keeps an old link.
  let motif = randomBytes(MotifSize, seed = 2)
  result = randomBytes(Window + 1000, seed = 1) & motif
  result.setLen(result.len + distance - MotifSize)
  result.add motif

proc chainAcrossRuns*(): seq[byte] =
  ## Four motifs that share a hash bucket, with runs of 7000 zeros in between. The
  ## last one repeats the first whole and only three or four bytes of the others.
  result = randomBytes(Window + 1000, seed = 3)
  let motif = randomBytes(MotifSize, seed = 4)
  for shared in [MotifSize, 4, 3]:
    result.add motif.toOpenArray(0, shared - 1)
    result.setLen(result.len + 7000)
  result.add motif

proc runAtBlockEnd*(level: int): tuple[data: seq[byte], stop: int] =
  ## The last token of the first block is a match of 258 zeros that ends at `stop`.
  ## 742 more zeros follow, then a copy of the 40 bytes in front of the run.
  var random = randomBytes(20_000, seed = 5)
  # A match less than 256 literals before the end of the block: levels 1 to 3 search at
  # every byte again, so none of them steps over the start of the run.
  for i in 0 ..< MotifSize:
    random[16_300 + i] = random[100 + i]
  var history = initHistory[int32](random.len, level)
  # A block of random bytes ends in two literals. A zero and a match take their
  # place: the run starts two bytes before the end of that block.
  let first = history.tokenBlock(random, 0, level)
  privateAccess(typeof(first))
  let start = first.stop - 2
  var data = random[0 ..< start]
  data.setLen(start + 1 + 258 + 742)
  data.add random[start - MotifSize ..< start]
  result = (data, start + 1 + 258)
