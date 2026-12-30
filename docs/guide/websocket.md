# Compress WebSocket messages

`permessage-deflate` ([RFC 7692](https://www.rfc-editor.org/rfc/rfc7692)) sends each message as
raw Deflate without its last four bytes. These two procs do that for one whole message. A
`string` holds text or any other bytes.

```nim
import std/strbasics
import nimDeflate

proc compressMessage(deflater: var Deflater, message: string): string =
  result = ""
  var output: array[4096, char]
  var at = 0 # message[at .. ^1] is still to be compressed
  while at < message.len:
    let r = deflater.feed(
      message.toOpenArray(at, message.high), output.toOpenArrayByte(0, output.high))
    at += r.consumed
    result.add output.toOpenArray(0, r.written - 1)
  var state = fsNeedOutput
  while state == fsNeedOutput:
    let r = deflater.flush(output.toOpenArrayByte(0, output.high))
    result.add output.toOpenArray(0, r.written - 1)
    state = r.state
  if result.len == 0:
    result = "\x00" # nothing new to flush: an empty message is this one byte
  else:
    result.setLen(result.len - 4) # 00 00 ff ff, which the other side puts back

proc decompressMessage(inflater: var Inflater, payload: string, cap: Natural): string =
  result = ""
  let input = payload & "\x00\x00\xff\xff"
  var output: array[4096, char]
  var at = 0 # input[at .. ^1] is still to be decoded
  var state = fsNeedOutput
  while state != fsNeedInput:
    let r = inflater.feed(
      input.toOpenArray(at, input.high), output.toOpenArrayByte(0, output.high))
    at += r.consumed
    if r.written > cap - result.len: # before `result` grows
      raise newException(ValueError, "message is over the cap of " & $cap & " bytes")
    result.add output.toOpenArray(0, r.written - 1)
    if r.state == fsDone:
      if not r.ok:
        raise newException(ValueError, "damaged message: " & describe(r.status))
      inflater = initInflater(dfRaw, int64.high) # a final block: the rest starts afresh
    state = r.state
  # A cut message stops inside a block. Only between blocks can an empty final one follow.
  var ending = inflater
  if not ending.feed("\x01\x00\x00\xff\xff", output.toOpenArrayByte(0, output.high)).ok:
    raise newException(ValueError, "damaged message: cut inside a block")

# A new pair for each message. The limit here would count all messages of an `Inflater`
# together, so it is left open, and `cap` bounds each message.
var deflater = initDeflater(dfRaw)
var inflater = initInflater(dfRaw, int64.high)
let payload = deflater.compressMessage("Hello")
doAssert inflater.decompressMessage(payload, cap = 1_000_000) == "Hello"

block: # checks of this page: not needed in your program
  # The RFC's own bytes: "Hello", "Hello" again with the context kept, and a final block.
  var rfc = initInflater(dfRaw, int64.high)
  for bytes in [
    "\xf2\x48\xcd\xc9\xc9\x07\x00", "\xf2\x00\x11\x00\x00",
    "\xf3\x48\xcd\xc9\xc9\x07\x00\x00", "\xf2\x48\xcd\xc9\xc9\x07\x00",
  ]:
    doAssert rfc.decompressMessage(bytes, cap = 5) == "Hello"
  for message in ["Hello", "", "", "bytes \x00\xff"]: # the same pair, context kept
    let sent = deflater.compressMessage(message)
    doAssert (sent == "\x00") == (message == "")
    doAssert inflater.decompressMessage(sent, message.len) == message
  doAssertRaises(ValueError):
    discard rfc.decompressMessage("\xf2\x48\xcd\xc9\xc9\x07\x00", cap = 4)
```

The bytes in the checks are the RFC's examples
[7.2.3.1](https://www.rfc-editor.org/rfc/rfc7692#section-7.2.3.1),
[7.2.3.2](https://www.rfc-editor.org/rfc/rfc7692#section-7.2.3.2) and
[7.2.3.4](https://www.rfc-editor.org/rfc/rfc7692#section-7.2.3.4). Your own compressed bytes may
differ from the RFC's and still be right.

## In your frames

- Set the RSV1 bit on the first frame of a compressed message only. Call `decompressMessage` only
  for a message that came with this bit.
- Join the payloads of all frames of a message first. Control frames (ping, pong, close) are never
  compressed.
- `cap` bounds the decoded message, not the payload. Limit the payload too while you join
  frames: one made to be slow can take a second for each megabyte and decode to nothing.
- After a `ValueError` close the connection. The `Inflater` stopped inside a message and cannot
  read the next one.
- Raw Deflate has no checksum. A cut message is refused, but changed bytes can also decode to
  another message without an error.

A sender may mark a block as the last one of its stream. The `Inflater` is then done and
would take no more input, so `decompressMessage` puts a new one in its place. What follows, in
this message or the next, cannot refer to text before that block. zlib's `inflate` ends there too.

## Keep the context or not

**Advice for a server: a new `Deflater` and a new `Inflater` for each message.** The RFC calls this
"no context takeover". Nothing is held while a connection is idle. Agree on it in your answer to
the client:

    Sec-WebSocket-Extensions: permessage-deflate; server_no_context_takeover; client_no_context_takeover

If you keep the pair of a connection instead, each message can refer to the 32 KB of text before
it. Many short messages that look alike then get much smaller, but each open connection holds
about 580 KB for writing and 47 KB for reading. 500 JSON messages of about 76 bytes, 37.9 KB in
all, became 34.0 KB with a new `Deflater` each and 8.9 KB with one kept (level 6).

Both sides must agree. If the client keeps its context and you use a new `Inflater` for each
message, its later messages fail as damaged. The other way round is safe: an `Inflater` that you
keep also reads messages that were each compressed afresh. A kept pair must see every compressed
message of its connection, in order.

## The four parameters

This library always writes with a window of 32 KB (15 bits) and reads every window size.

| Parameter | If you are the server | If you are the client |
|---|---|---|
| [`server_no_context_takeover`](https://www.rfc-editor.org/rfc/rfc7692#section-7.1.1.1) | Use a new `Deflater` for each message. Put it in the answer if the client offers it; you may also add it yourself. | The server starts each message afresh. You may use a new `Inflater` for each. |
| [`client_no_context_takeover`](https://www.rfc-editor.org/rfc/rfc7692#section-7.1.1.2) | Put it in the answer, offered or not, and use a new `Inflater` for each message. | If it is in the answer, use a new `Deflater` for each message. |
| [`server_max_window_bits`](https://www.rfc-editor.org/rfc/rfc7692#section-7.1.2.1) | Decline an offer with a value below 15; this is allowed. Take the client's next offer, or answer without the extension. For 15, put `server_max_window_bits=15` in the answer. | Leave it out: an `Inflater` reads every size. |
| [`client_max_window_bits`](https://www.rfc-editor.org/rfc/rfc7692#section-7.1.2.2) | Leave it out of the answer: an `Inflater` reads every size. | Leave it out of the offer, so the server cannot ask for less than 15. |

## What not to compress

Compression is a choice for each message: send it as it is, without RSV1, if it is

- short: with a new `Deflater`, 20 bytes became 22, 75 bytes of JSON 62, and 597 bytes 170. Start
  with a cutoff of a few hundred bytes, or none if you keep the context;
- compressed already, such as JPEG, PNG, zip, audio or video;
- encrypted, or other bytes without a pattern.

Do not compress [a secret beside text from the other side](http-response.md): the size can
reveal it. With the context kept, this includes text and secrets in earlier messages.

[Limits and errors](../limits.md) says what each status means. To send a stream without messages,
see [Compress a file larger than memory](compress-large.md#a-connection-whose-other-side-waits).
