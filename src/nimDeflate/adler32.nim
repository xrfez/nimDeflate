## Computes the Adler-32 checksum shared by the zlib reader and writer.

func adler32*(data: openArray[byte]): uint32 =
  ## The Adler-32 checksum of `data` (RFC 1950).
  var a = 1'u32
  var b = 0'u32
  var i = 0
  while i < data.len:
    let stop = min(data.len, i + 5552) # the most bytes before b can overflow 32 bits
    while i < stop:
      a += data[i].uint32
      b += a
      inc i
    a = a mod 65521
    b = b mod 65521
  result = (b shl 16) or a
