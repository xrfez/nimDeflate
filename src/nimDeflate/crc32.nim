## Computes the CRC-32 of a gzip header or member (RFC 1952).

from std/endians import littleEndian64

const Tables = block:
  # Table k advances the CRC of one byte past another k zero bytes.
  var tables: array[8, array[256, uint32]]
  for i in 0 .. 255:
    var c = i.uint32
    for _ in 0 ..< 8:
      c =
        if (c and 1) == 0:
          c shr 1
        else:
          (c shr 1) xor 0xedb88320'u32
    tables[0][i] = c
  for k in 1 .. 7:
    for i in 0 .. 255:
      let c = tables[k - 1][i]
      tables[k][i] = (c shr 8) xor tables[0][c and 255]
  tables

template accumulate(data: openArray[byte], seed: uint32): uint32 =
  var c = seed
  var i = 0
  while i <= data.len - 8:
    var raw, word: uint64
    copyMem(addr raw, addr data[i], 8)
    littleEndian64(addr word, addr raw)
    let v = word xor c.uint64
    c =
      Tables[7][v and 255] xor Tables[6][(v shr 8) and 255] xor
      Tables[5][(v shr 16) and 255] xor Tables[4][(v shr 24) and 255] xor
      Tables[3][(v shr 32) and 255] xor Tables[2][(v shr 40) and 255] xor
      Tables[1][(v shr 48) and 255] xor Tables[0][v shr 56]
    i += 8
  while i < data.len:
    c = (c shr 8) xor Tables[0][(c xor data[i].uint32) and 255]
    inc i
  not c

proc crc32*(data: openArray[byte]): uint32 {.raises: [].} =
  ## Returns the gzip checksum of `data`, zero for empty input.
  result = accumulate(data, uint32.high)

proc crc32Update*(data: openArray[byte], checksum: uint32): uint32 {.raises: [].} =
  ## Extends a finalized gzip checksum with `data`. Start with zero.
  result = accumulate(data, not checksum)
