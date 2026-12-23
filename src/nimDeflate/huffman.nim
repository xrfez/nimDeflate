## Huffman codes and the bit writer for the deflate compressor.
## Only what that compressor calls is exported.

import std/heapqueue

type
  BitWriter* = object
    ## Low-bit-first writer. `count` bits are buffered for the next output byte.
    pending: int
    count*: int

  Code* = object ## One canonical Huffman code.
    bits: int
    width*: int ## length in bits; zero means the symbol is unused

  CodeRun = object
    symbol, extra, width: int

  DynamicHeader* = object
    ## Widths of a fitted block, run-length packed and Huffman-coded again.
    literals, distances, count: int
    runs: seq[CodeRun]
    codes: seq[Code]
    cost*: int ## bits to write this header

# RFC 1951 section 3.2.7 order: the code-length alphabet is stored in this sequence.
const ClOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

proc addByte*(dst: var (string | seq[byte]), value: byte) {.inline.} =
  ## Appends one byte to the output.
  when dst is string:
    dst.add char(value)
  else:
    dst.add value

proc put*(
    w: var BitWriter, dst: var (string | seq[byte]), value, width: int
) {.inline.} =
  ## Appends the low `width` bits of `value`, flushing complete bytes to `dst`.
  w.pending = w.pending or (value shl w.count)
  w.count += width
  while w.count >= 8:
    dst.addByte byte(w.pending and 255)
    w.pending = w.pending shr 8
    w.count -= 8

proc put*(w: var BitWriter, dst: var (string | seq[byte]), code: Code) {.inline.} =
  ## Appends one Huffman code, flushing complete bytes to `dst`.
  w.put(dst, code.bits, code.width)

proc align*(w: var BitWriter, dst: var (string | seq[byte])) {.inline.} =
  ## Pads with zero bits and flushes the last byte to `dst`.
  w.put(dst, 0, (-w.count) and 7)

func canonical(widths: openArray[int]): seq[Code] =
  # Assign codes in symbol order within each width, then reverse them for
  # the low-bit-first writer. Only Huffman codes go out high bit first.
  var counts, next: array[16, int]
  for width in widths:
    inc counts[width]
  counts[0] = 0
  for i in 1 .. 15:
    next[i] = (next[i - 1] + counts[i - 1]) shl 1
  result = newSeq[Code](widths.len)
  for symbol, width in widths:
    var bits = 0
    for i in 0 ..< width:
      bits = (bits shl 1) or ((next[width] shr i) and 1)
    result[symbol] = Code(bits: bits, width: width)
    inc next[width]

proc treeWidths(freq: openArray[int], shift: int): seq[int] =
  # Ties go to the smaller symbol, then the earlier internal node.
  var heap: HeapQueue[tuple[weight, node: int]]
  for symbol, n in freq:
    if n > 0:
      heap.push((((n - 1) shr shift) + 1, symbol))

  result = newSeq[int](freq.len)
  if heap.len <= 1:
    # A literal-only block still names one distance code.
    let symbol =
      if heap.len == 0:
        0
      else:
        heap[0].node
    result[symbol] = 1
  else:
    var parent = newSeq[int](freq.len + heap.len - 1)
    var root = freq.len
    while heap.len > 1:
      let a = heap.pop()
      let b = heap.pop()
      parent[a.node] = root
      parent[b.node] = root
      heap.push((a.weight + b.weight, root))
      inc root

    # Parents follow their children, so a backwards pass gives all depths.
    var depth = newSeq[int](root)
    for node in countdown(root - 2, 0):
      if parent[node] != 0:
        depth[node] = depth[parent[node]] + 1
    for symbol in 0 ..< freq.len:
      result[symbol] = depth[symbol]

proc buildCodes*(freq: openArray[int], limit: int): seq[Code] =
  ## Canonical codes for `freq`, none longer than `limit` bits.
  # Halve weights, rounding up, until the tree fits. In the worst case
  # equal weights need 9 bits for 286 symbols or 5 for the header's 19.
  var shift = 0
  var widths = treeWidths(freq, shift)
  while max(widths) > limit:
    inc shift
    widths = treeWidths(freq, shift)
  result = canonical(widths)

func fixedLiterals(): seq[Code] =
  var widths: array[288, int]
  for i in 0 .. 143:
    widths[i] = 8
  for i in 144 .. 255:
    widths[i] = 9
  for i in 256 .. 279:
    widths[i] = 7
  for i in 280 .. 287:
    widths[i] = 8
  result = canonical(widths)

func fixedDistances(): seq[Code] =
  var widths: array[32, int]
  for width in widths.mitems:
    width = 5
  result = canonical(widths)

const
  FixedLit* = fixedLiterals() ## RFC 1951 fixed literal and length codes.
  FixedDist* = fixedDistances() ## RFC 1951 fixed distance codes.

func used(codes: openArray[Code]): int =
  result = codes.len
  while codes[result - 1].width == 0:
    dec result

proc addRun(runs: var seq[CodeRun], width, count: int) =
  # Symbol 16 repeats the last width, 17 and 18 stand for runs of zeros.
  var left = count
  if width != 0:
    runs.add CodeRun(symbol: width)
    dec left
  while left >= 3:
    if width != 0:
      let n = min(left, 6)
      runs.add CodeRun(symbol: 16, extra: n - 3, width: 2)
      left -= n
    elif left >= 11:
      let n = min(left, 138)
      runs.add CodeRun(symbol: 18, extra: n - 11, width: 7)
      left -= n
    else:
      runs.add CodeRun(symbol: 17, extra: left - 3, width: 3)
      left = 0
  for i in 0 ..< left:
    runs.add CodeRun(symbol: width)

proc dynamicHeader*(lit, dist: openArray[Code]): DynamicHeader =
  ## Packs code widths into runs and Huffman-codes those runs.
  ## The run codes are at most 7 bits: each width is stored in 3 bits.
  result = DynamicHeader(literals: lit.used, distances: dist.used)
  var widths: array[316, int]
  for i in 0 ..< result.literals:
    widths[i] = lit[i].width
  for i in 0 ..< result.distances:
    widths[result.literals + i] = dist[i].width

  var first = 0
  let total = result.literals + result.distances
  for i in 1 ..< total:
    if widths[i] != widths[first]:
      result.runs.addRun(widths[first], i - first)
      first = i
  result.runs.addRun(widths[first], total - first)

  var freq: array[19, int]
  for run in result.runs:
    inc freq[run.symbol]
  result.codes = buildCodes(freq, 7)
  result.count = 19
  # A nonzero width always follows the first four entries in ClOrder.
  while result.codes[ClOrder[result.count - 1]].width == 0:
    dec result.count
  result.cost = 14 + 3 * result.count
  for run in result.runs:
    result.cost += result.codes[run.symbol].width + run.width

proc writeHeader*(
    w: var BitWriter, dst: var (string | seq[byte]), header: DynamicHeader
) =
  ## Writes `header`: HLIT, HDIST, HCLEN, the code-length widths, then the runs.
  w.put(dst, header.literals - 257, 5)
  w.put(dst, header.distances - 1, 5)
  w.put(dst, header.count - 4, 4)
  for i in 0 ..< header.count:
    w.put(dst, header.codes[ClOrder[i]].width, 3)
  for run in header.runs:
    w.put(dst, header.codes[run.symbol])
    w.put(dst, run.extra, run.width)
