## Compiles the README examples and checks their decoded bytes.
##
## Changing the Adler-32 checksum in either example failed its decoded-byte check.
## Setting the first example's limit to zero failed "README growing decode".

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
  (
    block:
      doAssert decoded.ok() and dst == [byte('a')]
      doAssert grown.status == isOk and grown.data == @dst, "README growing decode"
  ),
  doAssert(decoded.ok() and dst == [byte('h'), byte('i')]),
)

when isMainModule:
  main()
