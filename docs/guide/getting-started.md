# Getting started

[Install the package](../../README.md#install), then run the example at the
[top of the README](../../README.md): it compresses a few bytes and reads them back under a limit.

Choose the call that matches your input and the amount of output you can accept.

- For zlib or raw Deflate with an unknown decoded size, [decode with a size limit](unknown-size.md).
- When you know the exact decoded size, [decode into a buffer](into-a-buffer.md).
- For gzip files, including ones with several members, [write and read gzip](gzip.md).
- To compress bytes or text, [compress bytes or text](compress.md).
