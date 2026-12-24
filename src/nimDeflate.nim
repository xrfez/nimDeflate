## Reads zlib and raw Deflate streams into fixed buffers or bounded, growing sequences.
## Writes zlib and raw Deflate streams.

import nimDeflate/deflate as encoder
import nimDeflate/inflate as decoder

export decoder except decodeBlocks, outputBound, trimExcess
export encoder.deflate, encoder.deflateRaw, encoder.addDeflate, encoder.addDeflateRaw
