## The whole-buffer calls by format, what the tests of the `Deflater` compare with.

import nimDeflate

proc packed*(data: openArray[byte], format: DeflateFormat, level = 6): seq[byte] =
  ## The stream of the whole-buffer call.
  case format
  of dfRaw:
    result = deflateRaw(data, level)
  of dfZlib:
    result = deflate(data, level)
  of dfGzip:
    result = gzip(data, level)
