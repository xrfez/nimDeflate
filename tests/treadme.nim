## Compiles the README examples and checks their decoded bytes.
##
## Changing the Adler-32 checksum in either example failed its decoded-byte check.
## Setting the first example's limit to zero failed "README round trip".
## The gzip example failed to compile before gzip was exported.

import std/[assertions, macros, strutils]

macro readmeExamples(checks: varargs[untyped]): untyped =
  ## Keep imports at the top level and run each example in its own scope.
  let readme = staticRead("../README.md")
  let fence = "```nim\n"
  result = newStmtList()
  let body = newStmtList()
  var after = 0
  for check in checks:
    let start = readme.find(fence, after) + fence.len
    let stop = readme.find("```", start)
    let example = newStmtList()
    for node in parseStmt(readme.substr(start, stop - 1)):
      if node.kind == nnkImportStmt:
        result.add node
      else:
        example.add node
    example.add check
    body.add newBlockStmt(example)
    after = stop + 3
  result.add newProc(postfix(ident"main", "*"), body = body)

readmeExamples(
  doAssert(decoded.status == isOk and decoded.data == @data, "README round trip"),
  doAssert(decoded.status == isOk and dst == [byte('a')], "README buffer decode"),
  doAssert(
    decoded.ok and decoded.data == @data and decoded.used == packed.len, "README gzip"
  ),
)

when isMainModule:
  main()
