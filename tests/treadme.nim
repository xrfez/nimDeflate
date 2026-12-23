## Compiles the README example and checks its decoded byte.
##
## Seen to fail: with the README example's Adler-32 changed, its assertion failed.

import std/[assertions, macros, strutils]

macro readmeExample(): untyped =
  ## The example's imports stay at the top level; the rest of it, and the check of
  ## its result, become the body of `main`.
  let readme = staticRead("../README.md")
  let fence = "```nim\n"
  let start = readme.find(fence) + fence.len
  let stop = readme.find("```", start)
  result = newStmtList()
  let body = newStmtList()
  for node in parseStmt(readme.substr(start, stop - 1)):
    if node.kind == nnkImportStmt:
      result.add node
    else:
      body.add node
  body.add quote do:
    doAssert decoded.ok() and dst == [byte('a')]
  result.add newProc(postfix(ident"main", "*"), body = body)

readmeExample()

when isMainModule:
  main()
