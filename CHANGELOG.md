# Changelog

## Unreleased

### Writing

- Compressing small inputs uses less memory and time.

## 0.2.0 (2026-12-23)

- Adds `deflate(src, level)` to write zlib streams with compression levels 0 to 9.
- Adds `inflate` and `inflateRaw` to decode streams of unknown size up to a byte limit.

## 0.1.0 (2026-12-23)

First release. Reads zlib and raw Deflate streams into fixed-size caller buffers
with typed statuses and byte counts.

Not yet: compression, gzip, growing output (the decoded size must be known
beforehand), streaming, and preset dictionaries.
