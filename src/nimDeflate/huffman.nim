## Huffman codes and the bit writer for the deflate compressor.
## Only what that compressor calls is exported.

import std/bitops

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

  Node = object
    weight, symbol, parent: int

  DynamicHeader* = object
    ## Widths of a fitted block, run-length packed and Huffman-coded again.
    literals, distances, count: int
    runs: seq[CodeRun]
    codes: seq[Code]
    cost*: int ## bits to write this header

const
  MaxLitLenSymbols = 286
  # RFC 1951 section 3.2.7 order: the code-length alphabet is stored in this sequence.
  ClOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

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

func canonical(codes: var openArray[Code], counts: array[16, int]) =
  # Assign codes in symbol order within each width, then reverse them for
  # the low-bit-first writer. Only Huffman codes go out high bit first.
  var next: array[1 .. 15, int]
  for i in 2 .. 15:
    next[i] = (next[i - 1] + counts[i - 1]) shl 1
  for code in codes.mitems:
    let width = code.width
    if width != 0:
      code.bits = int(reverseBits(uint16(next[width])) shr (16 - width))
      inc next[width]

func canonical(widths: openArray[int]): seq[Code] =
  var counts: array[16, int]
  result = newSeq[Code](widths.len)
  for symbol, width in widths:
    inc counts[width]
    result[symbol].width = width
  canonical(result, counts)

proc sortLeaves(nodes: var openArray[Node], count: int) =
  # Shell sort orders the leaves in place by weight and then by symbol.
  for gap in [121, 40, 13, 4, 1]:
    for i in gap ..< count:
      let leaf = nodes[i]
      var j = i
      while j >= gap:
        let prev = nodes[j - gap]
        if (prev.weight, prev.symbol) <= (leaf.weight, leaf.symbol):
          break
        nodes[j] = prev
        j -= gap
      nodes[j] = leaf

func takeSmallest(
    nodes: openArray[Node], leaf, branch: var int, leafEnd, branchEnd: int
): int {.inline.} =
  # Leaves win ties with branches. Branches of equal weight leave in creation order.
  if leaf == leafEnd or
      (branch < branchEnd and nodes[branch].weight < nodes[leaf].weight):
    result = branch
    inc branch
  else:
    result = leaf
    inc leaf

proc treeWidths(nodes: var openArray[Node], count: int): int =
  ## Leaves each leaf's depth in its `parent` field and returns the largest depth.
  sortLeaves(nodes, count)
  var leaf = 0
  var branch = count
  let root = 2 * count - 2
  # Merge the two lightest nodes. Each new branch weighs at least as much
  # as the previous one, so appending it keeps the branch queue ordered.
  for i in count .. root:
    let a = takeSmallest(nodes, leaf, branch, count, i)
    let b = takeSmallest(nodes, leaf, branch, count, i)
    nodes[i].weight = nodes[a].weight + nodes[b].weight
    nodes[a].parent = i
    nodes[b].parent = i

  # A parent follows its children. Replace each parent index with the depth
  # once the parent's depth is available.
  nodes[root].parent = 0
  for i in countdown(root - 1, 0):
    let depth = nodes[nodes[i].parent].parent + 1
    nodes[i].parent = depth
    result = max(result, depth)

proc fittedCodes(
    freq: openArray[int], limit: int, nodes: var openArray[Node]
): seq[Code] =
  var count = 0
  for symbol, n in freq:
    if n > 0:
      nodes[count] = Node(weight: n, symbol: symbol)
      inc count

  result = newSeq[Code](freq.len)
  if count == 0:
    # A literal-only block still names one distance code.
    result[0].width = 1
  elif count == 1:
    result[nodes[0].symbol].width = 1
  else:
    # Halve the weights, rounding up, until the tree fits. Rounding can
    # create new ties, so each retry sorts again by both weight and symbol.
    # The weights eventually all reach one. In the worst case equal weights need
    # 9 bits for 286 symbols or 5 for the header's 19.
    var shift = 0
    while treeWidths(nodes, count) > limit:
      inc shift
      for i in 0 ..< count:
        nodes[i].weight = ((freq[nodes[i].symbol] - 1) shr shift) + 1
    var counts: array[16, int]
    for i in 0 ..< count:
      let depth = nodes[i].parent
      result[nodes[i].symbol].width = depth
      inc counts[depth]
    canonical(result, counts)

proc buildCodes*(freq: openArray[int], limit: int): seq[Code] =
  ## Canonical codes for `freq`, none longer than `limit` bits.
  if freq.len <= MaxLitLenSymbols:
    # The leaves and branches are filled as they enter their queues.
    var nodes {.noinit.}: array[2 * MaxLitLenSymbols - 1, Node]
    result = fittedCodes(freq, limit, nodes)
  else:
    # Deflate's alphabets fit in the stack workspace above.
    var nodes = newSeq[Node](2 * freq.len - 1)
    result = fittedCodes(freq, limit, nodes)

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
