## Compiles the README examples and checks their decoded bytes.
##
## Changing the Adler-32 checksum in either example failed its decoded-byte check.
## Setting the first example's limit to zero failed "README round trip".
## The gzip example failed to compile before gzip was exported.
## A fourth nim block added to README.md, or one of the three removed, stops the
## compile with both numbers.

import std/[assertions, macros, strutils]

func nimBlocks(text: string): seq[string] =
  ## The code of every fenced nim block of `text`, in order.
  result = @[]
  let parts = text.split("```nim\n")
  for i in 1 ..< parts.len:
    result.add parts[i].split("```", 1)[0]

macro readmeExamples(checks: varargs[untyped]): untyped =
  ## Pairs each nim block of README.md with a check, in order, and runs each in its
  ## own scope, with imports kept at the top level.
  let blocks = nimBlocks(staticRead("../README.md"))
  if blocks.len != checks.len:
    error(
      "README.md has " & $blocks.len & " nim blocks, treadme has " & $checks.len &
        " checks"
    )
  result = newStmtList()
  let body = newStmtList()
  for i, check in checks:
    let example = newStmtList()
    for node in parseStmt(blocks[i]):
      if node.kind == nnkImportStmt:
        result.add node
      else:
        example.add node
    example.add check
    body.add newBlockStmt(example)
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
