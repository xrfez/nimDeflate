## Reads zlib, raw Deflate and gzip into fixed buffers or bounded, growing sequences.
## Writes zlib, raw Deflate, and gzip streams.
## `initInflater` and `feed` read a stream in pieces, `initDeflater` and `feed` write
## one, when its input or output does not fit in memory. `flush` hands out all that was
## compressed so far, for a reader that waits.
## `crc32` and `adler32` give the checksums of PNG, zip and zlib data.
## Every call takes its input as bytes or as text, and `toString` gives a
## result as text.

import nimDeflate/adler32 as adlerSum
import nimDeflate/crc32 as crcSum
import nimDeflate/deflate as encoder
import nimDeflate/deflater as pieceWriter
import nimDeflate/inflate as decoder
import nimDeflate/gunzip as gzipReader
import nimDeflate/pieceblocks as blockReader
import nimDeflate/pieces as pieceReader
import nimDeflate/textforms

# Every name is listed, so that a new symbol in a module does not become public by itself.
export decoder.InflateStatus, decoder.InflateResult, decoder.Inflated
export decoder.describe, decoder.ok
export decoder.inflate, decoder.inflateRaw, decoder.inflateInto, decoder.inflateRawInto
export encoder.deflate, encoder.deflateRaw, encoder.addDeflate, encoder.addDeflateRaw
export encoder.gzip, encoder.addGzip
export gzipReader.gunzip, gzipReader.gunzipInto
export blockReader.FeedState
export pieceReader.DeflateFormat, pieceReader.FeedResult, pieceReader.Inflater
export pieceReader.initInflater, pieceReader.feed, pieceReader.ok, pieceReader.status
export pieceWriter.Deflater, pieceWriter.initDeflater, pieceWriter.feed
export pieceWriter.flush
export crcSum.crc32, adlerSum.adler32
export textforms.deflate, textforms.deflateRaw, textforms.gzip
export textforms.addDeflate, textforms.addDeflateRaw, textforms.addGzip
export textforms.inflate, textforms.inflateRaw, textforms.gunzip
export textforms.inflateInto, textforms.inflateRawInto, textforms.gunzipInto
export textforms.crc32, textforms.adler32
export textforms.feed, textforms.toString
