# Changelog

## Unreleased

Adds `deflate(src, level)` to write zlib streams with compression levels 0 to 9.

## 0.1.0 (2026-12-23)

First release. Reads zlib and raw Deflate streams into fixed-size caller buffers
with typed statuses and byte counts.

Not yet: no compression, no gzip, the decoded size must be known beforehand (no
output that grows), no streaming, and preset dictionaries are refused.
