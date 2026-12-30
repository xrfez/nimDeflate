# Answer with a compressed body

Pass the request's `Accept-Encoding`, the body and its content type. A missing
or empty header gets a plain body. An explicit `gzip` entry takes priority over
`*`, and a zero weight rules out the entry; weights are not compared.
[RFC 9110, section 12.5.3](https://www.rfc-editor.org/rfc/rfc9110#section-12.5.3)

Start with a cutoff of a few hundred bytes. For small bodies, the gzip wrapper,
extra header and time spent compressing can outweigh the savings. Text, JSON,
JavaScript, XML and SVG are good candidates. JPEG, PNG and zip already use
compression. Use level 1 per request and level 6 when you keep the result.
Send gzip, not `deflate`: programs disagree on whether `deflate` has the zlib wrapper.
[RFC 9110, section 8.4.1](https://www.rfc-editor.org/rfc/rfc9110#section-8.4.1)

Do not compress a page that holds a secret beside text from the request: its
size can reveal the secret (BREACH). Give the gzip form its own ETag, and leave
a body alone that already has a `Content-Encoding`.

Include `Vary: Accept-Encoding` even for a plain body so caches keep the two
forms apart. Add `Accept-Encoding` to any existing `Vary` list.
`Content-Length` counts the bytes a GET would send, for HEAD too.

```nim
import std/[assertions, asyncdispatch, asynchttpserver, strutils]
import nimDeflate

proc acceptsGzip(acceptEncoding: string): bool =
  for entry in acceptEncoding.toLowerAscii.split(','):
    let parts = entry.split(';')
    let coding = parts[0].strip
    let allowed = parts.len == 1 or parts[1].contains({'1'..'9'})
    case coding
    of "gzip":
      return allowed
    of "*":
      result = allowed
    else:
      discard

proc prepareBody(
    acceptEncoding, body, contentType: string
): tuple[body: string, gzipped: bool] =
  let mediaType = contentType.split(';', maxsplit = 1)[0].strip.toLowerAscii
  let compressible =
    mediaType.startsWith("text/") or
    mediaType in ["application/json", "application/javascript", "application/xml"] or
    mediaType.endsWith("+json") or mediaType.endsWith("+xml")
  if body.len >= 300 and compressible and acceptsGzip(acceptEncoding):
    result.body.addGzip(body, level = 1)
    result.gzipped = true
  else:
    result.body = body

# Call this from your asynchttpserver handler.
proc sendBody(req: Request, body, contentType: string) {.async.} =
  let accepted = seq[string](req.headers.getOrDefault("Accept-Encoding")).join(",")
  let reply = prepareBody(accepted, body, contentType)
  let headers = newHttpHeaders({"Content-Type": contentType, "Vary": "Accept-Encoding"})
  if reply.gzipped:
    headers["Content-Encoding"] = "gzip"
  headers["Content-Length"] = $reply.body.len
  # Empty on HEAD, or a kept-open client reads the body as the next reply.
  await req.respond(Http200,
    if req.reqMethod == HttpHead: "" else: reply.body, headers)

# A split only at the first ';', or a weight with no digit 1 to 9 taken as
# consent, makes these checks fail. So does letting '*' win over explicit gzip.
doAssert not acceptsGzip("gzip;q=00"), "gzip;q=00 was taken as consent"
doAssert not acceptsGzip("gzip;q=0;x=1"), "gzip;q=0;x=1 was taken as consent"
for weight in ["0", "0.", "0.0", "0.00", "0.000"]:
  doAssert not acceptsGzip("gzip;q=" & weight), "zero gzip weight was ignored"
doAssert not acceptsGzip("*, GZip ; Q = 0.0"), "explicit gzip must override wildcard"
doAssert acceptsGzip("gzip, *;q=0") and not acceptsGzip("*;q=0")
let body = "one line of a response\n".repeat(100)
for mediaType in [
  "Text/Plain; charset=utf-8", "application/json", "application/javascript",
  "application/xml", "image/svg+xml", "application/problem+json",
]:
  let reply = prepareBody("br, *;q=0.5", body, mediaType)
  let decoded = gunzip(reply.body, limit = body.len)
  doAssert reply.gzipped and decoded.ok and decoded.toString == body, mediaType
doAssert prepareBody("", body, "text/plain") == (body, false),
  "missing encoding must stay plain"
doAssert prepareBody("gzip", "short", "text/plain") == ("short", false),
  "small body must stay plain"
doAssert prepareBody("gzip", body, "image/png") == (body, false), "PNG must stay plain"
```
