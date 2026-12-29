# Answer with a compressed body

Pass the request's `Accept-Encoding` value, the body and its content type. Use an empty
string if the header is missing. This example sends a plain body when the value is empty.
An explicit `gzip` entry controls gzip even when `*` is also present. An explicit zero
weight rules out that choice. If the client rules out both gzip and a plain body, the
response is `406 Not Acceptable`.
[RFC 9110, section 12.5.3](https://www.rfc-editor.org/rfc/rfc9110#section-12.5.3)

When a plain body is acceptable, the example compresses only text, JSON and XML. Formats
such as JPEG, PNG and zip already use compression. For bodies under 256 bytes, the gzip
wrapper, extra header and time spent compressing often outweigh the savings. Adjust the
cutoff for your responses. Use level 1 when compressing for each request and level 6 when
you compress once and keep the result. When only gzip is acceptable, the example uses it
even for a small body. This example offers gzip because HTTP implementations disagree
about the `deflate` wrapper.
[RFC 9110, section 8.4.1](https://www.rfc-editor.org/rfc/rfc9110#section-8.4.1)

The length counts the bytes you actually send. Include `Vary: Accept-Encoding` even for a
plain reply so a cache can keep the two forms apart. If you already set `Vary`, add
`Accept-Encoding` to its list.

```nim
import std/[assertions, asyncdispatch, asynchttpserver, strutils, tables]
import nimDeflate

const MinGzipSize = 256

type Reply = object
  code: HttpCode
  body: string
  headers: HttpHeaders

proc quality(parameter: string): float =
  let parts = parameter.split('=', maxsplit = 1)
  if parts.len == 2 and parts[0].strip == "q":
    let digits = parts[1].strip.split('.', maxsplit = 1)
    let whole = digits[0]
    let fraction =
      if digits.len == 2:
        digits[1]
      else:
        ""
    # HTTP weights are 0 or 1, with up to three decimal places.
    if whole in ["0", "1"] and fraction.len <= 3 and fraction.allCharsInSet(
      {'0' .. '9'}
    ) and (whole == "0" or fraction.allCharsInSet({'0'})):
      result = parseFloat(whole & "." & fraction & "0")

proc prepareReply(acceptEncoding, body, contentType: string): Reply =
  var weights: Table[string, float]
  for member in acceptEncoding.toLowerAscii.split(','):
    let parts = member.split(';', maxsplit = 1)
    weights[parts[0].strip] =
      if parts.len == 1:
        1.0
      else:
        quality(parts[1])

  let wildcard = weights.getOrDefault("*", -1.0)
  let gzipWeight = weights.getOrDefault("gzip", wildcard)
  let identityDefault = if wildcard == 0: 0.0 else: -1.0
  let identityWeight = weights.getOrDefault("identity", identityDefault)
  let mediaType = contentType.split(';', maxsplit = 1)[0].strip.toLowerAscii
  let compressible =
    mediaType.startsWith("text/") or mediaType in [
      "application/json", "application/xml"
    ]

  result = Reply(
    code: Http200,
    headers: newHttpHeaders({"Content-Type": contentType, "Vary": "Accept-Encoding"}),
  )
  if gzipWeight > 0 and (
    identityWeight == 0 or
    (gzipWeight >= identityWeight and body.len >= MinGzipSize and compressible)
  ):
    result.body.addGzip(body, level = 1)
    result.headers["Content-Encoding"] = "gzip"
  elif identityWeight == 0:
    result.code = Http406
  else:
    result.body = body
  result.headers["Content-Length"] = $result.body.len

# Call this from your asynchttpserver handler.
proc sendBody(req: Request, body, contentType: string) {.async.} =
  let accepted = seq[string](req.headers.getOrDefault("Accept-Encoding")).join(",")
  let reply = prepareReply(accepted, body, contentType)
  await req.respond(reply.code, reply.body, reply.headers)

# Allowing a zero gzip weight makes the plain-body check below fail.
let body = "one line of a response\n".repeat(100)
for accepted in [" GZip ; Q = 0.5 ", "br, *;q=0.25", "gzip"]:
  let reply = prepareReply(accepted, body, "Text/Plain; charset=utf-8")
  doAssert reply.code == Http200 and reply.headers["Content-Encoding"] == "gzip"
  doAssert reply.headers["Content-Length"] == $reply.body.len
  doAssert reply.headers["Vary"] == "Accept-Encoding"
  let decoded = gunzip(reply.body, limit = body.len)
  doAssert decoded.ok and decoded.toString == body

for accepted in [
  "", "br", "gzip;q=0, *", "gzip;q=0.000", "gzip;q=2", "gzip;q=1.001", "gzip;q=0.0001",
  "gzip;q=0.1e0", "gzip;x=1", "gzip;q=0.5, identity;q=1", "*;q=0, identity",
]:
  let reply = prepareReply(accepted, body, "text/plain")
  doAssert reply.code == Http200 and reply.body == body,
    "expected plain body for " & accepted
  doAssert not reply.headers.hasKey("Content-Encoding"),
    "plain body was labelled as gzip"
  doAssert reply.headers["Vary"] == "Accept-Encoding"
  doAssert reply.headers["Content-Length"] == $body.len

for (text, contentType) in {
  "short": "text/plain", body: "image/png", body: "application/zip"
}:
  let reply = prepareReply("gzip", text, contentType)
  doAssert reply.body == text and not reply.headers.hasKey("Content-Encoding"),
    "expected plain body for " & contentType & " of " & $text.len & " bytes"

doAssert prepareReply("*;q=0", body, "text/plain").code == Http406
let forced = prepareReply("gzip, identity;q=0", "short", "text/plain")
doAssert forced.code == Http200 and forced.headers["Content-Encoding"] == "gzip"
```
