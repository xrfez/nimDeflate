## Messages between the two procs of docs/guide/websocket.md and C zlib, which one Python
## process runs. The page's program becomes part of this file, so its own checks run too.
## Without Python 3.8 or newer with zlib, skip the exchange locally and fail if CI is set.
## Each of these changes to the page's procs failed here. With the four bytes not put back,
## even "Hello" was "cut inside a block". With the cap counted over the connection, the
## second message was over it. With a new context on our side only, the RFC's second
## message had "a match reaches before the start of the data", and zlib's were refused too.
## Without the cap, or with the check after the loop, "memory" failed. Without the check of
## the status, or of the end of the message, we took payloads that zlib refused. Without a
## new `Inflater` after a final block, the message after it came out empty.
## An empty message sent as no bytes, or one `flush` call only, made zlib refuse ours.
## The held-memory check is left out where `getMaxMem` is not declared.

import std/[assertions, base64, macros, os, osproc, random, streams, strutils]

macro pageProgram(): untyped =
  let parts = staticRead("../docs/guide/websocket.md").split("```")
  doAssert parts.len == 3 and parts[1].startsWith("nim")
  parseStmt(parts[1].substr("nim".len))

pageProgram()

const Tail = "\x00\x00\xff\xff"

# One request a line, one answer a line, the bytes in base64. `new` starts both contexts.
# `read` refuses what our side has to refuse: what zlib refuses, and a message that does
# not end between two blocks, which zlib itself would wait on.
const Peer = """
import base64, sys, zlib

def read(decoder, payload):
    data = decoder.decompress(payload + b"\0\0\xff\xff")
    while decoder.eof:
        rest = decoder.unused_data
        decoder = zlib.decompressobj(-15)
        data += decoder.decompress(rest)
    ending = decoder.copy()
    ending.decompress(b"\1\0\0\xff\xff")
    if not ending.eof:
        raise zlib.error("cut")
    return decoder, data

def finished(data):
    encoder = zlib.compressobj(wbits=-15)
    return encoder.compress(data) + encoder.flush()

for line in sys.stdin:
    command, _, text = line.rstrip("\r\n").partition(" ")
    data = base64.b64decode(text) if command != "new" else b""
    if command == "new":
        encoder = zlib.compressobj(wbits=-int(text))
        decoder = zlib.decompressobj(-15)
    elif command == "write":
        data = encoder.compress(data) + encoder.flush(zlib.Z_SYNC_FLUSH)
        assert data.endswith(b"\0\0\xff\xff")
        data = data[:-4]
    elif command == "finish":
        half = len(data) // 2
        data = finished(data[:half]) + finished(data[half:]) + b"\0"
    elif command == "read":
        try:
            decoder, data = read(decoder, data)
        except zlib.error:
            print("refused", flush=True)
            continue
    print("ok " + base64.b64encode(data).decode(), flush=True)
"""

proc noise(rng: var Rand, size: int): string =
  result = newString(size)
  for c in result.mitems:
    c = char(rng.rand(255))

proc records(count: int): string =
  result = ""
  for i in 1 .. count:
    result.add "{\"id\":" & $(i * i) & ",\"name\":\"item " & $(i mod 7) & "\"}\n"

proc messages(): seq[string] =
  var rng = initRand(7692)
  result = @["", "Hello", "Hello", "", "", "x", "\x00", "\xff"]
  for i in 1 .. 30:
    result.add records(i)
  for size in [1, 5, 100, 4085, 4090, 4096, 4097, 8192, 40_000]:
    result.add rng.noise(size)
  result.add [records(12_000), "", rng.noise(100_000), "Hello"]

proc newInflater(): Inflater =
  initInflater(dfRaw, int64.high)

proc refusal(inflater: Inflater, payload: string, cap: int): string =
  ## Why the message is refused, or "" if it is not. The caller's context stays as it is.
  result = ""
  var copy = inflater
  try:
    discard copy.decompressMessage(payload, cap)
  except ValueError as e:
    result = e.msg

type Zlib = object
  process: Process
  sent, received: int

proc ask(z: Zlib, command, data: string): string =
  ## zlib's answer, or "refused".
  let input = z.process.inputStream
  input.writeLine(command & " " & data)
  input.flush()
  result = z.process.outputStream.readLine()
  doAssert result.startsWith("ok ") or result == "refused", result

proc start(z: Zlib, windowBits = 15) =
  doAssert z.ask("new", $windowBits) == "ok "

proc give(z: Zlib, command, data: string): string =
  let answer = z.ask(command, encode(data))
  doAssert answer != "refused", "zlib refused a message"
  result = decode(answer.substr("ok ".len))

proc checkSending(z: var Zlib, all: seq[string], kept: bool, level: int) =
  var deflater = initDeflater(dfRaw, level)
  z.start()
  for i, message in all:
    if not kept:
      deflater = initDeflater(dfRaw, level)
      z.start()
    let payload = deflater.compressMessage(message)
    doAssert z.give("read", payload) == message,
      "zlib read another message " & $i & ", level " & $level & ", kept " & $kept
    inc z.sent

proc checkReceiving(
    z: var Zlib, all: seq[string], command: string, kept: bool, windowBits: int
) =
  var inflater = newInflater()
  z.start(windowBits)
  for i, message in all:
    if not kept:
      inflater = newInflater()
      z.start(windowBits)
    let label =
      "message " & $i & " by " & command & ", window " & $windowBits & ", kept " & $kept
    let payload = z.give(command, message)
    if message.len > 0:
      doAssert "over the cap" in inflater.refusal(payload, message.len - 1), label
    doAssert inflater.decompressMessage(payload, message.len) == message, label
    inc z.received

proc checkDamage(z: Zlib, payload: string): bool =
  ## Whether both sides refuse the payload. They must agree, also on the data.
  var inflater = newInflater()
  z.start()
  let answer = z.ask("read", encode(payload))
  result = answer == "refused"
  let reason = inflater.refusal(payload, int.high)
  doAssert result == (reason != ""), "zlib: " & answer & ", ours: " & reason
  if result:
    doAssert reason.startsWith("damaged message: "), reason
  else:
    doAssert inflater.decompressMessage(payload, int.high) == decode(answer.substr(3))

proc checkDamaged(z: Zlib) =
  var deflater = initDeflater(dfRaw)
  let payload = deflater.compressMessage(records(20))
  for cut in 0 ..< payload.len:
    doAssert z.checkDamage(payload[0 ..< cut]), "a cut at " & $cut & " was accepted"
  var refused = 0
  for i in 0 ..< payload.len:
    var changed = payload
    changed[i] = char(changed[i].ord xor (1 shl (i mod 8)))
    refused += ord(z.checkDamage(changed))
  doAssert refused > 0

proc exchange(python: string) =
  var z = Zlib(
    process:
      startProcess(python, args = ["-I", "-c", Peer], options = {poStdErrToStdOut})
  )
  defer:
    z.process.close()
  let all = messages()
  for kept in [true, false]:
    for level in [1, 6]:
      z.checkSending(all, kept, level)
    for windowBits in [9, 12, 15]:
      z.checkReceiving(all, "write", kept, windowBits)
  z.checkReceiving(all, "finish", kept = true, windowBits = 15)
  z.checkDamaged()
  z.process.inputStream.close()
  doAssert z.process.waitForExit() == 0
  echo z.sent, " messages read by zlib, ", z.received, " messages read from zlib"

when declared(getMaxMem):
  block memory: # first, while the most memory held so far is small
    var deflater = initDeflater(dfRaw)
    let part = deflater.compressMessage(newString(65536)) & Tail
    let payload = part.repeat(300) # 19 MB of zeros
    let before = getMaxMem()
    doAssert "over the cap" in newInflater().refusal(payload, 100_000)
    doAssert getMaxMem() - before < 2_000_000, "the message was held before the cap"

block zlib:
  const Python = when defined(windows): "python" else: "python3"
  const Probe = "import sys, zlib; sys.exit(sys.version_info < (3, 8))"
  let exe = findExe(Python)
  var ready = false
  if exe.len > 0:
    try:
      ready = execCmdEx(quoteShellCommand([exe, "-I", "-c", Probe])).exitCode == 0
    except OSError:
      discard # A launcher on PATH may have no interpreter behind it.
  if ready:
    exchange(exe)
  else:
    doAssert not existsEnv("CI"), "Python 3.8 or newer with zlib is required in CI"
    echo "Skipping the exchange because Python 3.8 or newer with zlib is unavailable"
