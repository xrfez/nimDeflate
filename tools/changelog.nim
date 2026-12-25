## Prints the notes of a release: the section of CHANGELOG.md for the version a tag names.
## .github/workflows/release.yml puts them on the draft release.
##
##   nim r tools/changelog.nim v1.2.3
##
## A section starts at `## <version>`, with or without more words after the version, and ends at
## the next `#` or `##` heading. A heading inside a fenced code block is text. The tag is refused,
## with exit code 1, when it is not `v` and the version of nimDeflate.nimble, or when the
## changelog has no section for that version or an empty one.

import std/[os, strutils]

const Usage = "usage: changelog v<version>"

proc nimbleVersion(nimble: string): string =
  ## The version a nimble file gives, as in `version = "1.2.3"`.
  result = ""
  for line in nimble.splitLines:
    let equals = line.find('=')
    if equals >= 0 and line.substr(0, equals - 1).strip == "version":
      result = line.substr(equals + 1).strip.strip(chars = {'"'})
  if result.len == 0:
    raise newException(ValueError, "nimDeflate.nimble gives no version")

proc fence(line: string): tuple[marks, rest: string] =
  ## The run of three or more backticks or tildes that starts `line`, and what follows it;
  ## both empty when the line is no fence of a code block.
  result = ("", "")
  let text = line.strip(trailing = false)
  if text.startsWith("```") or text.startsWith("~~~"):
    var length = 3
    while length < text.len and text[length] == text[0]:
      inc length
    let rest = text.substr(length)
    # Backticks later on the line make it inline code.
    if text[0] == '~' or '`' notin rest:
      result = (text.substr(0, length - 1), rest)

proc section(changelog, version: string): string =
  ## The text under the heading of `version`, without the blank lines around it.
  var found, inside = false
  var open = "" # the marks of the code block the line is in
  var lines: seq[string] = @[]
  for line in changelog.splitLines:
    let (marks, rest) = line.fence
    if open.len == 0 and (line.startsWith("# ") or line.startsWith("## ")):
      let words = line.splitWhitespace
      inside = words.len > 1 and words[0] == "##" and words[1] == version
      found = found or inside
    elif inside:
      lines.add line
    if open.len == 0:
      open = marks
    elif marks.startsWith(open) and rest.isEmptyOrWhitespace:
      open = ""
  result = lines.join("\n").strip(chars = {'\n'})
  if not found:
    raise newException(ValueError, "CHANGELOG.md has no section `## " & version & "`")
  if result.isEmptyOrWhitespace:
    raise newException(
      ValueError, "the section `## " & version & "` of CHANGELOG.md is empty"
    )

proc releaseNotes*(tag, nimble, changelog: string): string =
  ## The changelog section of the release `tag`. Raises `ValueError`, saying what is wrong,
  ## when the tag is not the nimble file's version or the section is missing or empty.
  let version = nimble.nimbleVersion
  if tag != "v" & version:
    raise newException(
      ValueError,
      "the tag " & tag & " is not v" & version & ", the version in nimDeflate.nimble",
    )
  result = changelog.section(version)

proc main() =
  if paramCount() != 1:
    quit Usage
  let root = currentSourcePath().parentDir.parentDir
  try:
    echo releaseNotes(
      paramStr(1), readFile(root / "nimDeflate.nimble"), readFile(root / "CHANGELOG.md")
    )
  except ValueError as e:
    quit e.msg

when isMainModule:
  main()
