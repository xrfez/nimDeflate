## Reads zlib and raw Deflate streams and writes zlib streams.

import nimDeflate/deflate as encoder
import nimDeflate/inflate

export inflate except adler32
export encoder.deflate
