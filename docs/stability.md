# What a new version may change

## Now, below 1.0

A 0.x release may change calls. The [changelog](../CHANGELOG.md) says how.

## From 1.0

Versions follow [semantic versioning](https://semver.org/) over what `import nimDeflate` gives.

These are promised:

- The names of the types and calls.
- The names, order, types and defaults of parameters, and the type a call returns.
- The fields of the types.
- The enum values and their `$`. No value is added to `InflateStatus`, `FeedState` or
  `DeflateFormat` before 2.0, so a `case` over one needs no `else`.
- What each [status](limits.md#what-a-status-means) means.
- No call raises an exception, whatever the stream holds. A compression level that is not
  0 to 9 is a mistake in the program: it stops with a `RangeDefect`, in every build.
- No decode gives more bytes than your limit or your buffer allows.
- The systems listed under [Systems and Nim versions](limits.md#systems-and-nim-versions), and
  use at compile time as described there.

A minor release may add calls, overloads, types, fields, and parameters with a default at the
end. Code that calls the library goes on compiling. A call kept in a variable of a proc type is
not covered: its type may have to change.

Version 1.0 runs on Nim 2.2.0 up to the newest Nim at its release. A later minor release may drop
a Nim version that nim-lang no longer maintains, and the changelog says so. A Nim version that
comes out later may need a newer release of this library.

A call that is to be removed is first marked deprecated in a minor release. It stays until the
next major release removes it.

These are not promised, and may change in any release:

- The modules below the package, imported as `nimDeflate/...`.
- The words that `describe` returns. Compare the status.
- The compressed bytes. Within one release they are the same on every system. Another release
  may give different bytes, and the changelog names such a change.
- Speed.
- How much room a `sizeHint` reserves within your limit.
- The size of an `Inflater` or a `Deflater`, and what a `Deflater` holds on the heap.

## A test that holds

In your own program's tests, check a round trip and the status, not the compressed bytes:

```nim
import nimDeflate

let restored = inflate(deflate("hi"), limit = 2)
doAssert restored.status == isOk and restored.toString == "hi"
```
