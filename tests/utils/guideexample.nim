import std/[assertions, strutils, syncio]

proc firstNimExample*(page: string): string =
  ## Reads the first fenced `nim` program from `page`.
  const opening = "\n```nim\n"
  let text = readFile(page).replace("\r\n", "\n")
  let first = text.find(opening)
  let last = text.find("\n```\n", first + opening.len)
  doAssert first >= 0 and last >= 0, "missing complete Nim program in " & page
  result = text.substr(first + opening.len, last)
