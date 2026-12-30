# nimDeflate documentation

| You want to | Read |
|---|---|
| Install the library and run your first round trip | [Getting started](guide/getting-started.md) |
| Compress bytes or text as zlib, raw Deflate or gzip | [Compress bytes or text](guide/compress.md) |
| Compress a file or stream that does not fit in memory | [Compress a large file](guide/compress-large.md) |
| Decode zlib or raw Deflate when the output size is unknown | [Decode with a size limit](guide/unknown-size.md) |
| Decode directly into a buffer you already have | [Decode into a buffer](guide/into-a-buffer.md) |
| Write gzip or read a file with several gzip members | [Write and read gzip](guide/gzip.md) |
| Read a .gz file line by line | [Read a .gz file line by line](guide/gz-lines.md) |
| Unpack a file or stream that does not fit in memory | [Unpack a large file](guide/large-files.md) |
| Take a gzip upload from strangers | [Unpack an upload under a cap](guide/uploads.md) |
| Decode a whole HTTP body or read it in chunks | [Decode an HTTP body](guide/http.md) |
| Send a gzip response when the client accepts it | [Answer with a compressed body](guide/http-response.md) |
| Compress the messages of a WebSocket (`permessage-deflate`) | [Compress WebSocket messages](guide/websocket.md) |
| Write a PNG file, or a compressed stream in a PDF | [Write a PNG file or a PDF stream](guide/png.md) |
| Read or write the data of one ZIP entry | [Read and write one ZIP entry](guide/zip-entry.md) |
| Compute the CRC-32 of a PNG chunk or zip entry, or an Adler-32 | [`crc32`](api.md#crc32) and [`adler32`](api.md#adler32) |
| Move a program from zippy or qippy | [Move from zippy or qippy](guide/from-zippy.md) |
| Look up a function, a type or what it raises | [API reference](api.md) |
| Interpret a status or check an input constraint | [Limits and errors](limits.md) |
| Know what a new version may change | [Stability](stability.md) |
| Change the library code | [Architecture](architecture.md) |

Each complete Nim example can be copied and run on its own. The test suite runs them all.
