## Reads zlib, raw Deflate and gzip into fixed buffers or bounded, growing sequences.
## Writes zlib and raw Deflate streams.

import nimDeflate/deflate as encoder
import nimDeflate/inflate as decoder
import nimDeflate/gunzip as gzipReader

export decoder except decodeBlocks, outputBound, trimExcess
export encoder.deflate, encoder.deflateRaw, encoder.addDeflate, encoder.addDeflateRaw
export gzipReader.gunzip, gzipReader.gunzipInto
