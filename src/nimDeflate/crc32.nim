## Computes the CRC-32 of gzip, zip and PNG (RFC 1952), whole or in pieces.

const BlockBytes = 16

const Tables = block:
  # Table k advances the CRC of one byte past another k zero bytes.
  var tables: array[BlockBytes, array[256, uint32]]
  for i in 0 .. 255:
    var c = i.uint32
    for _ in 0 ..< 8:
      c =
        if (c and 1) == 0:
          c shr 1
        else:
          (c shr 1) xor 0xedb88320'u32
    tables[0][i] = c
  for k in 1 ..< tables.len:
    for i in 0 .. 255:
      let c = tables[k - 1][i]
      tables[k][i] = (c shr 8) xor tables[0][c and 255]
  tables

func loadWord(data: openArray[byte], at: static int): uint32 {.inline.} =
  result =
    data[at].uint32 or (data[at + 1].uint32 shl 8) or (data[at + 2].uint32 shl 16) or
    (data[at + 3].uint32 shl 24)

func foldWord(word: uint32, trailing: static int): uint32 {.inline.} =
  # `trailing` is the number of bytes of the block that follow this word.
  result =
    Tables[trailing + 3][word and 255] xor Tables[trailing + 2][(word shr 8) and 255] xor
    Tables[trailing + 1][(word shr 16) and 255] xor Tables[trailing][word shr 24]

func slice8(data: openArray[byte], c: uint32): uint32 {.inline.} =
  foldWord(loadWord(data, 4), 0) xor foldWord(loadWord(data, 0) xor c, 4)

func slice16(data: openArray[byte], c: uint32): uint32 {.inline.} =
  # The incoming remainder is XORed into the first word. CRC is linear over XOR:
  # the remainder of the block is the XOR of the remainders that each byte would
  # leave if it were alone, followed by zeros up to the end of the block. Table k
  # gives that remainder for a byte with k bytes after it.
  result =
    foldWord(loadWord(data, 12), 0) xor foldWord(loadWord(data, 8), 4) xor
    foldWord(loadWord(data, 4), 8) xor foldWord(loadWord(data, 0) xor c, 12)

func accumulate(data: openArray[byte], seed: uint32): uint32 {.inline.} =
  var c = seed
  var i = 0
  # Round down to a complete block. Each increment fits within data.len.
  let blockEnd = data.len and not (BlockBytes - 1)
  while i < blockEnd:
    c = slice16(data.toOpenArray(i, i +% (BlockBytes - 1)), c)
    i = i +% BlockBytes
  while i <= data.len - 8:
    c = slice8(data.toOpenArray(i, i +% 7), c)
    i = i +% 8
  while i < data.len:
    c = (c shr 8) xor Tables[0][(c xor data[i].uint32) and 255]
    i = i +% 1
  result = not c

func crc32Whole(data: openArray[byte]): uint32 =
  accumulate(data, uint32.high)

func crc32Update*(data: openArray[byte], checksum: uint32): uint32 =
  ## Extends the checksum of the preceding bytes with `data`. Start at 0.
  accumulate(data, not checksum)

func crc32*(data: openArray[byte], previous = 0'u32): uint32 {.inline, raises: [].} =
  ## Returns the CRC-32 that gzip, zip and PNG store, 0 for empty input. To go on after
  ## earlier bytes, pass their checksum as `previous`: `crc32(b, crc32(a))` is the
  ## checksum of `a` followed by `b`. In PNG it covers the type and the data of a chunk,
  ## not the length: `crc32(data, crc32("IDAT"))`.
  # A start that is given no seed takes fewer instructions on a short input. The C
  # compiler drops this test where `previous` is left out.
  if previous == 0:
    crc32Whole(data)
  else:
    crc32Update(data, previous)
