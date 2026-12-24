# Getting started

Follow the [installation and round-trip example](../../README.md#install) in the README.

Choose the call that matches your input and the amount of output you can accept.

- For zlib or raw Deflate with an unknown decoded size, [decode with a size limit](unknown-size.md).
- When you know the exact decoded size, [decode into a buffer](into-a-buffer.md).
- For gzip files, including ones with several members, [write and read gzip](gzip.md).
- To compress bytes or text, [compress bytes or text](compress.md).
