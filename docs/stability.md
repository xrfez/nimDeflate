# What a new version may change

## Now, below 1.0

A 0.x release may change calls. The [changelog](../CHANGELOG.md) says how.

## From 1.0

Versions follow [semantic versioning](https://semver.org/) over what `import nimDeflate` gives.

These are promised:

- The names of the types and calls.
- The order and types of parameters.
- The fields of the types.
- The enum values and their `$`. No value is added to `InflateStatus`, `FeedState` or
  `DeflateFormat` before 2.0, so a `case` over one needs no `else`.
- What each [status](limits.md#what-a-status-means) means.
- Support for Nim 2.2.0 and newer.
- The systems listed under [Systems and Nim versions](limits.md#systems-and-nim-versions).
- Use at compile time, as described [there](limits.md#systems-and-nim-versions).

These are not promised, and may change in any release:

- The modules below the package, imported as `nimDeflate/...`.
- The words that `describe` returns. Compare the status.
- The compressed bytes. Within one release they are the same on every system. Another release
  may give different bytes, and the changelog names such a change.
- Speed.
- How much room a `sizeHint` reserves within your limit.
- The size of an `Inflater`.

A call that is to be removed is first marked deprecated in a minor release. It stays until the
next major release removes it.

## A test that holds

In your own program's tests, check a round trip and the status, not the compressed bytes:

```nim
import nimDeflate

let restored = inflate(deflate("hi"), limit = 2)
doAssert restored.status == isOk and restored.toString == "hi"
```
