## Reads zlib, raw Deflate and gzip into fixed buffers or bounded, growing sequences.
## Writes zlib, raw Deflate, and gzip streams.
## `initInflater` and `feed` read a stream in pieces, when its input or output
## does not fit in memory.

import nimDeflate/deflate as encoder
import nimDeflate/inflate as decoder
import nimDeflate/gunzip as gzipReader
import nimDeflate/pieceblocks as blockReader
import nimDeflate/pieces as pieceReader

export decoder except decodeBlocks, outputBound, trimExcess
export encoder.deflate, encoder.deflateRaw, encoder.addDeflate, encoder.addDeflateRaw
export encoder.gzip, encoder.addGzip
export gzipReader.gunzip, gzipReader.gunzipInto
export blockReader.FeedState
export pieceReader.DeflateFormat, pieceReader.FeedResult, pieceReader.Inflater
export pieceReader.initInflater, pieceReader.feed, pieceReader.ok, pieceReader.status
