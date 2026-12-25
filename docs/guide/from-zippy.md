# Move a program from zippy or qippy

qippy is a fork of zippy and names these calls the same. `src` is your input, a `string` or
bytes, and `limit` is the most decoded bytes you can accept.

| Their call | Ours |
|---|---|
| `compress(src)`, `compress(src, level)`, or with `dataFormat = dfGzip` | `gzip(src)`, `gzip(src, level)` |
| `compress(src, dataFormat = dfZlib)` | `deflate(src)` |
| `compress(src, dataFormat = dfDeflate)` | `deflateRaw(src)` |
| `compress` of a `string`, keeping a `string` | `var packed = ""`, then `packed.addGzip(src)`, `addDeflate` or `addDeflateRaw` |
| `uncompress(src)`, or with `dfDetect` | `gunzip(src, limit)` for gzip, `inflate(src, limit)` for zlib |
| `uncompress(src, dfGzip)` | `gunzip(src, limit)` |
| `uncompress(src, dfZlib)` | `inflate(src, limit)` |
| `uncompress(src, dfDeflate)` | `inflateRaw(src, limit)` |
| qippy's `maxSize = n` | `limit = n` |
| zippy's pointer and length | a view of the memory as `src`, shown below |
| `level = DefaultCompression` | leave `level` out: it is 6 |

For a pointer `p` and a length `len`:

```nim fragment
let packed = gzip(toOpenArray(cast[ptr UncheckedArray[byte]](p), 0, len - 1))
```

## What is different

- **You name the format; nothing detects it.** For a gzip file or a `gzip` header, call `gunzip`.
  For zlib data, call `inflate`. See [the wrong decoder](../limits.md#the-wrong-decoder), and
  [Decode an HTTP body](http.md) for `Content-Encoding`.
- **Every decode takes a limit.** `uncompress` in zippy has no parameter for one, and qippy's
  `maxSize` has a default. Choose a [bound your program can afford](../limits.md#output-and-buffers).
- **A bad stream gives a status, not an exception.** `except ZippyError` (or `QippyError`) goes
  and a check of `ok` comes. Without the check, you use [partial or unverified
  bytes](../limits.md#what-a-status-means).
- **Decoding returns a result, not the bytes.** Take `data` for bytes or `toString` for text.
  Compressing returns `seq[byte]`.
- **Levels are 0 to 9.** zippy's `NoCompression`, `BestSpeed` and `BestCompression` are not
  defined here: write 0, 1 and 9. There is no -1 (leave `level` out) and no -2 (Huffman
  only). Check a [level from your settings](../limits.md#common-mistakes) before the call.
- **The compressed bytes differ.** A test that compares them with stored output of zippy or
  qippy breaks; [compare what they decode to](../stability.md#a-test-that-holds).
- **`gunzip` returns every member of a [gzip file](gzip.md).** As of zippy 0.10.20, two equal
  members give only the first, as success, and two different ones are refused. As of qippy
  0.2.5, two or three equal members give only the first, as success; two different ones, or an
  empty first member, are refused. A limit sized for one member can now give `isTooLong`.
- **The checksums come with `import nimDeflate`.** `crc32` and `adler32` replace `zippy/crc` and
  `zippy/adler32`. Pass the checksum of the bytes before as the second argument to go on.

## While you import both

`dfGzip` and `dfZlib` exist in zippy and here, so `let f = dfGzip` is ambiguous. Write
`CompressedDataFormat.dfGzip` for theirs or `DeflateFormat.dfGzip` for ours.

## Before and after

With zippy:

```nim fragment
import zippy

let packed = compress("hello") # gzip
try:
  echo uncompress(packed)
except ZippyError as e:
  echo e.msg
```

With nimDeflate:

```nim
import nimDeflate

let packed = gzip("hello")
let decoded = gunzip(packed, limit = 1_000_000)
if decoded.ok:
  echo decoded.toString # hello
else:
  echo describe(decoded.status)

doAssert decoded.ok and decoded.toString == "hello", "gzip round trip"
```

## When to stay

- You read or write ZIP or tar archives. zippy and qippy have calls for them;
  nimDeflate has none.
- Speed matters more to you than a required limit and a status. zippy and qippy both
  compress faster on most data, often to larger output; qippy also decodes text faster.
  Measure on your own data.
- You do not want to change your calls. nimDeflate has no calls shaped like theirs.
