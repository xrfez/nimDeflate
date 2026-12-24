## Type-checked by tpieces for a 32-bit system: the loop a caller writes.

import nimDeflate

proc advance(src: openArray[byte], dst: var openArray[byte]) =
  var s = initInflater(dfGzip, limit = 1024)
  var pos, size: int
  let r = s.feed(src, dst, final = true)
  pos += r.consumed
  size += r.written

var dst: array[16, byte]
advance([], dst)
