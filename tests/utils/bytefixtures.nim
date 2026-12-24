## Deterministic byte fixtures for the inflate and Adler-32 checks.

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
