## C zlib calls and instruction-count stubs for the benchmark.

import std/[dynlib, strformat]

type
  CheckError* = object of CatchableError

  # The layout is zlib's z_stream, including the platform-sized unsigned longs.
  ZStream = object
    nextIn: ptr byte
    availIn: cuint
    totalIn: culong
    nextOut: ptr byte
    availOut: cuint
    totalOut: culong
    msg: cstring
    state: pointer
    zalloc: proc(opaque: pointer, items, size: cuint): pointer {.cdecl.}
    zfree: proc(opaque, address: pointer) {.cdecl.}
    opaque: pointer
    dataType: cint
    adler, reserved: culong

  ZAction = proc(s: ptr ZStream): cint {.cdecl.}
  ZStep = proc(s: ptr ZStream, flush: cint): cint {.cdecl.}
  ZlibRow* = object ## A C zlib stream reused for all records of a benchmark row.
    stream: ZStream
    reset, finish: ZAction
    step: ZStep
    capacity*: int ## Output capacity for a whole record.

  ZlibPiece* = object
    ## The result of one inflate call, kept for the instruction-count replay.
    remainingIn, remainingOut: cuint
    code: cint

const
  Libz =
    when defined(windows):
      "(zlib1|zlib).dll"
    elif defined(macosx):
      "libz(.1|).dylib"
    else:
      "libz.so.1"
  ZOk = 0.cint
  ZStreamEnd = 1.cint
  ZFinish = 4.cint
  ZNoFlush = 0.cint

var
  version: proc(): cstring {.cdecl.}
  inflateInit2:
    proc(s: ptr ZStream, wbits: cint, version: cstring, size: cint): cint {.cdecl.}
  deflateInit2: proc(
    s: ptr ZStream,
    level, methodId, wbits, memLevel, strategy: cint,
    version: cstring,
    size: cint,
  ): cint {.cdecl.}
  inflateReset, inflateEnd, deflateReset, deflateEnd: ZAction
  inflateStep, deflateStep: ZStep
  deflateBound: proc(s: ptr ZStream, size: culong): culong {.cdecl.}

proc loadZlib*() =
  ## Loads C zlib for the lifetime of the process.
  let lib = loadLibPattern(Libz)
  if lib == nil:
    raise newException(CheckError, "The benchmark could not load C zlib.")
  # The benchmark and its workers keep the library loaded for their lifetime.
  template bindSymbol(target, symbol: untyped) =
    target = cast[typeof(target)](lib.checkedSymAddr(symbol))

  bindSymbol(version, "zlibVersion")
  bindSymbol(inflateInit2, "inflateInit2_")
  bindSymbol(inflateReset, "inflateReset")
  bindSymbol(inflateStep, "inflate")
  bindSymbol(inflateEnd, "inflateEnd")
  bindSymbol(deflateInit2, "deflateInit2_")
  bindSymbol(deflateReset, "deflateReset")
  bindSymbol(deflateStep, "deflate")
  bindSymbol(deflateEnd, "deflateEnd")
  bindSymbol(deflateBound, "deflateBound")

template checkZlib(call, expected, context, action: untyped) =
  let status = call
  if status != expected:
    raise newException(CheckError, context & ": " & action & " returned " & $status)

proc zlibVersion*(): cstring =
  ## Returns the loaded library's version string.
  version()

proc initZlib*(
    z: var ZlibRow, level: range[0 .. 9], gzip: bool, size: int, context: string
) =
  ## Opens a row. Level zero opens a decoder for records of up to `size` bytes.
  ## Other levels open an encoder for records of up to `size` bytes.
  let
    wbits = if gzip: 31.cint else: 15.cint
    version = zlibVersion()
    streamSize = sizeof(ZStream).cint
  if level == 0:
    checkZlib(
      inflateInit2(addr z.stream, wbits, version, streamSize),
      ZOk,
      context,
      "inflateInit2",
    )
    z.reset = inflateReset
    z.step = inflateStep
    z.finish = inflateEnd
    z.capacity = size
  else:
    # Deflate method, default memory level and default strategy.
    checkZlib(
      deflateInit2(addr z.stream, level.cint, 8, wbits, 8, 0, version, streamSize),
      ZOk,
      context,
      "deflateInit2",
    )
    z.reset = deflateReset
    z.step = deflateStep
    z.finish = deflateEnd
    z.capacity = deflateBound(addr z.stream, size.culong).int

proc zlibRecord*(
    z: var ZlibRow, record: string, output: var openArray[byte], context: string, i: int
): int =
  ## Resets the stream, processes a whole record, and returns the bytes written.
  var unused: byte # zlib refuses a nil output, also where it has nothing to write
  let s = addr z.stream
  checkZlib(z.reset(s), ZOk, context, &"record {i} reset")
  s.nextIn = cast[ptr byte](record.cstring)
  s.availIn = record.len.cuint
  s.nextOut =
    if output.len > 0:
      addr output[0]
    else:
      addr unused
  s.availOut = output.len.cuint
  checkZlib(z.step(s, ZFinish), ZStreamEnd, context, &"record {i} finish")
  result = s.totalOut.int

proc close*(z: var ZlibRow) =
  ## Frees the stream opened by `initZlib`.
  discard z.finish(addr z.stream)

proc written*(piece: ZlibPiece, capacity: int): int {.inline.} =
  ## Returns the bytes written into a piece buffer of `capacity` bytes.
  capacity - piece.remainingOut.int

iterator zlibPieces*(
    z: var ZlibRow, record: string, output: var openArray[byte], context: string, i: int
): ZlibPiece =
  ## Resets a zlib decoder and yields after each call. The next call overwrites `output`.
  let s = addr z.stream
  checkZlib(z.reset(s), ZOk, context, &"record {i} reset")
  s.nextIn = cast[ptr byte](record.cstring)
  s.availIn = 0
  var offered = 0
  while true:
    if s.availIn == 0:
      let size = min(record.len - offered, output.len)
      s.availIn = size.cuint
      offered += size
    s.nextOut = addr output[0]
    s.availOut = output.len.cuint
    let code = z.step(s, ZNoFlush)
    if code != ZStreamEnd:
      checkZlib(code, ZOk, context, &"record {i} inflate")
    yield ZlibPiece(remainingIn: s.availIn, remainingOut: s.availOut, code: code)
    if code == ZStreamEnd:
      break

proc glueReset(s: ptr ZStream): cint {.cdecl.} =
  ZOk

proc glueStep(s: ptr ZStream, flush: cint): cint {.cdecl.} =
  s.totalOut = s.availOut
  result = ZStreamEnd

proc gluePieceStep(s: ptr ZStream, flush: cint): cint {.cdecl.} =
  # Replay exactly the input and output boundaries of the real inflate calls.
  let piece = cast[ptr ZlibPiece](s.opaque)
  s.opaque = cast[pointer](cast[uint](piece) + sizeof(ZlibPiece).uint)
  s.availIn = piece.remainingIn
  s.availOut = piece.remainingOut
  result = piece.code

proc stubCalls*(z: var ZlibRow, replay: var seq[ZlibPiece]) =
  ## Starts an instruction-count batch with calls replaced by stubs.
  ## Keep `replay` alive and unchanged through the batch. Empty selects whole-record stubs.
  z.reset = glueReset
  z.step = glueStep
  if replay.len != 0:
    z.step = gluePieceStep
    z.stream.opaque = addr replay[0]
