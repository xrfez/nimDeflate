## Compiles the README examples and checks their decoded bytes.
##
## Changing the Adler-32 checksum in either example failed its decoded-byte check.
## Setting the first example's limit to zero failed "README round trip".
## The gzip example failed to compile before gzip was exported.
## Without the count check a fourth `doAssert false` passed unnoticed; with it
## the compile stops: "README.md has 4 nim blocks, treadme has 3 checks".
## One of the three removed stops it with 2 blocks and 3 checks.
## A fourth `doAssert false` under `~~~nim`, under a backtick fence with a space
## before or after `nim`, or under an indented fence, stopped the compile the
## same way. The first example without `import nimDeflate` stopped the compile:
## "README nim block 1 does not import nimDeflate".

import std/[assertions, macros, strutils]

func nimBlocks(text: string): seq[string] =
  ## Code of every fenced nim block of `text`, in order.
  ## A fence line, stripped, starts with three or more backticks or tildes.
  ## The word after the marks, stripped, names the language; nim matches any
  ## case. The block ends at the next fence of the same character.
  result = @[]
  var open = false
  var mark = '\0'
  var code = ""
  for line in text.splitLines:
    let stripped = line.strip
    var fenceMark = '\0'
    var lang = ""
    if stripped.len >= 3 and (stripped[0] == '`' or stripped[0] == '~'):
      var n = 0
      while n < stripped.len and stripped[n] == stripped[0]:
        inc n
      if n >= 3:
        fenceMark = stripped[0]
        let word = stripped[n .. ^1].strip
        if word.len > 0:
          let cut = word.find(' ')
          lang =
            if cut < 0:
              word
            else:
              word[0 ..< cut]
    if not open:
      if fenceMark != '\0' and lang.toLowerAscii == "nim":
        open = true
        mark = fenceMark
        code = ""
    elif fenceMark == mark:
      result.add code
      open = false
    else:
      if code.len > 0:
        code.add '\n'
      code.add line
  if open:
    result.add code

func importFault(code: string, number: int): string =
  ## Names block `number` when `code` does not itself import nimDeflate.
  var found = false
  for line in code.splitLines:
    let s = line.strip
    if s == "import nimDeflate" or s.startsWith("import nimDeflate ") or
        s.startsWith("import nimDeflate,") or s.startsWith("import nimDeflate#"):
      found = true
  if not found:
    result = "nim block " & $number & " does not import nimDeflate"

macro readmeExamples(checks: varargs[untyped]): untyped =
  ## Pairs each nim block of README.md with a check, in order, and runs each in
  ## its own scope. Each block must itself import nimDeflate.
  let blocks = nimBlocks(staticRead("../README.md"))
  if blocks.len != checks.len:
    error(
      "README.md has " & $blocks.len & " nim blocks, treadme has " & $checks.len &
        " checks"
    )
  result = newStmtList()
  let body = newStmtList()
  for i, check in checks:
    let fault = importFault(blocks[i], i + 1)
    if fault.len > 0:
      error("README " & fault)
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

block fence_forms:
  doAssert nimBlocks("```nim\nlet a = 1\n```") == @["let a = 1"]
  doAssert nimBlocks("~~~nim\ndoAssert false\n~~~") == @["doAssert false"],
    "tilde fence was not counted"
  doAssert nimBlocks("``` nim\ndoAssert false\n```") == @["doAssert false"],
    "space before nim was not counted"
  doAssert nimBlocks("```nim \ndoAssert false\n```") == @["doAssert false"],
    "space after nim was not counted"
  doAssert nimBlocks("    ```nim\ndoAssert false\n    ```") == @["doAssert false"],
    "indented fence was not counted"
  doAssert nimBlocks("```NIM\ndoAssert false\n```") == @["doAssert false"],
    "NIM fence was not counted"
  doAssert nimBlocks("```nim extra\nlet a = 1\n```") == @["let a = 1"],
    "the word after the fence was not the language"
  doAssert nimBlocks("```text\nlet a = 1\n```") == @[], "a text block was counted"
  doAssert nimBlocks("~~~nim\nlet a = 1\n```\n~~~\n") == @["let a = 1\n```"],
    "a different fence character ended the block"

block block_imports:
  doAssert importFault("let a = 1", 1) == "nim block 1 does not import nimDeflate",
    "a block without import nimDeflate was accepted"
  doAssert importFault("import nimDeflate\nlet a = 1", 2) == ""
  doAssert importFault("  import nimDeflate  ", 3) == ""

when isMainModule:
  main()
