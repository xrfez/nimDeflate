## Deterministic byte fixtures for the checks of both directions and of Adler-32.

type Lcg* = object
  s*: uint64

proc next*(r: var Lcg): int =
  r.s = r.s * 6364136223846793005'u64 + 1442695040888963407'u64
  result = int(r.s shr 33)

proc randomBytes*(n: int, seed: uint64, range = 256): seq[byte] =
  var r = Lcg(s: seed)
  result = newSeq[byte](n)
  for b in result.mitems:
    b = byte(r.next() mod range)

proc bytesOf*(s: string): seq[byte] =
  for c in s:
    result.add c.byte

proc noise*(n: int): seq[byte] =
  ## Bytes that hardly repeat: about one token each.
  var state = 12345'u32
  result = newSeq[byte](n)
  for b in result.mitems:
    state = state * 1664525'u32 + 1013904223'u32
    b = byte(state shr 24)

proc pages*(n: int): seq[byte] =
  ## The text of a printed table, as a PDF page holds it.
  result = newSeqOfCap[byte](n)
  var row = 0
  while result.len < n:
    let line =
      "BT /F1 10 Tf 36 " & $(750 - row mod 60 * 12) & " Td (Row " & $row & "  " &
      $(row * 37) & ".00) Tj ET\n"
    for c in line:
      result.add c.byte
    inc row
  result.setLen(n)

proc chainOfMatches*(literals: int): seq[byte] =
  ## Ends with a step of `literals` literals and a match of 258 bytes: from each
  ## position to the next the longest match grows, by one byte until the last.
  ## The shorter a match, the nearer its source, so that the first one, of three
  ## bytes, is in reach at level 4 and up.
  let target = noise(literals + 258 + 40)
  for i in countdown(literals, 0):
    let length =
      if i == literals:
        258
      else:
        i + 3
    result.add target.toOpenArray(i, i + length - 1)
    result.add target[i + length] xor 255
  result.add target
