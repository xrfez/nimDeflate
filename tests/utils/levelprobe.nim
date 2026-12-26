## Every call that takes a compression level, for tests/tdeflate.nim. As a program,
## `levelprobe <level>` makes each call at that level, which may be any `int`, and prints
## its name with the message of the RangeDefect that stopped it, or with "went on".
## `levelprobe <level> <call>` makes one call and catches nothing.

import nimDeflate

type
  Level* = range[0 .. 9]
  Call* = enum
    deflateBytes
    deflateRawBytes
    gzipBytes
    addDeflateBytes
    addDeflateRawBytes
    addGzipBytes
    deflateText
    deflateRawText
    gzipText
    addDeflateText
    addDeflateRawText
    addGzipText
    startDeflater

const
  Bytes = [104'u8, 101, 108, 108, 111]
  Text = "hello"

proc compress*(call: Call, dst: var string, level: Level) =
  ## Makes `call` at `level`. Those that append do so to `dst`.
  case call
  of deflateBytes:
    discard deflate(Bytes, level)
  of deflateRawBytes:
    discard deflateRaw(Bytes, level)
  of gzipBytes:
    discard gzip(Bytes, level)
  of addDeflateBytes:
    dst.addDeflate(Bytes, level)
  of addDeflateRawBytes:
    dst.addDeflateRaw(Bytes, level)
  of addGzipBytes:
    dst.addGzip(Bytes, level)
  of deflateText:
    discard deflate(Text, level)
  of deflateRawText:
    discard deflateRaw(Text, level)
  of gzipText:
    discard gzip(Text, level)
  of addDeflateText:
    dst.addDeflate(Text, level)
  of addDeflateRawText:
    dst.addDeflateRaw(Text, level)
  of addGzipText:
    dst.addGzip(Text, level)
  of startDeflater:
    discard initDeflater(dfZlib, level)

proc compressed*(call: Call, level: int): string =
  ## What `call` appends at a level from a program's settings. For use in a `const`.
  result = ""
  call.compress(result, level)

when isMainModule:
  import std/[os, strutils]

  let level = parseInt(paramStr(1))
  if paramCount() > 1:
    discard parseEnum[Call](paramStr(2)).compressed(level)
  else:
    for call in Call:
      var outcome = "went on"
      try:
        discard call.compressed(level)
      except RangeDefect as e:
        outcome = e.msg
      echo call, ": ", outcome
