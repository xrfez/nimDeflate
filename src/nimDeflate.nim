## Reads zlib and raw Deflate streams into fixed buffers or bounded, growing sequences.
## Writes zlib streams.

import nimDeflate/deflate as encoder
import nimDeflate/inflate as decoder

export decoder except adler32
export encoder.deflate, encoder.addDeflate
