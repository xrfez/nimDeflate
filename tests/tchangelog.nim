## tools/changelog.nim, which picks the notes of a release out of the changelog: the section of
## the tag's version and nothing else, and a refusal that says what is wrong.
##
## Seen to fail: without `tag != "v" & version`, "v1.1.0 was accepted"; without `not found`,
## "a missing section: the section `## 1.1.0` of CHANGELOG.md is empty"; without the emptiness
## check, "an empty section was accepted"; with `startsWith` for `words[1] == version`, the
## notes of 1.0.0 are those of 1.0.0-rc1; without `open.len == 0` before the heading check,
## the section ends inside its code block; without the check of `rest`, a fence with a language
## closes a block; without `marks.startsWith(open)`, tildes close a backtick block; without the
## backtick check in `fence`, inline code opens one; without the check for `# `, "a `#` heading
## did not end the section"; without `words.len > 1`, a bare `## ` is an index error; without the
## check of the nimble version's length, "a nimble file without a version was accepted".

import std/[assertions, strutils]

import ../tools/changelog

const Log = """
# Changelog

## Unreleased

- not out yet

## 2.0.0 (2026-03-01)

### Fixed

- in the middle

```md
## 1.0.0
~~~
## 1.0.0 is code after tildes too
```nim
## 1.0.0 is still code
```

```inline``` code opens no block.

## 1.0.0-rc1

- the candidate

## 1.0.0 (2026-01-01)

- the first

## 0.9.0

## 0.8.0

- the last
"""

proc nimble(version: string): string =
  "# Package\n\nversion       = \"" & version & "\"\nauthor = \"x\"\n"

proc notes(version: string, log = Log): string =
  releaseNotes("v" & version, nimble(version), log)

proc refusal(tag, nimbleText: string): string =
  ## What `releaseNotes` says against the release, "" when it accepts it.
  result = ""
  try:
    discard releaseNotes(tag, nimbleText, Log)
  except ValueError as e:
    result = e.msg

block in_the_middle_with_code:
  let got = notes("2.0.0")
  doAssert got.startsWith("### Fixed\n\n- in the middle"), got
  doAssert got.endsWith("```inline``` code opens no block."), got
  doAssert "## 1.0.0 is still code" in got, got

block the_last_one:
  doAssert notes("0.8.0") == "- the last"

block not_the_release_candidate:
  doAssert notes("1.0.0") == "- the first", notes("1.0.0")
  doAssert notes("1.0.0-rc1") == "- the candidate", notes("1.0.0-rc1")

block crlf:
  doAssert notes("1.0.0", Log.replace("\n", "\r\n")) == "- the first"

block other_headings:
  doAssert notes("0.8.0", Log & "\n# Older releases\n\n- elsewhere\n") == "- the last",
    "a `#` heading did not end the section"
  doAssert notes("1.0.0", Log.replace("## Unreleased", "## ")) == "- the first"

block missing:
  # `## Unreleased` is not the section of the version about to be released.
  let said = refusal("v1.1.0", nimble("1.1.0"))
  doAssert said == "CHANGELOG.md has no section `## 1.1.0`",
    "a missing section: " & said

block empty:
  let said = refusal("v0.9.0", nimble("0.9.0"))
  doAssert said.len > 0, "an empty section was accepted"
  doAssert said == "the section `## 0.9.0` of CHANGELOG.md is empty", said

block another_version:
  for tag in ["v1.1.0", "2.0.0", "v2.0.0-rc1"]:
    let said = refusal(tag, nimble("2.0.0"))
    doAssert said.len > 0, tag & " was accepted"
    doAssert said ==
      "the tag " & tag & " is not v2.0.0, the version in nimDeflate.nimble", said

block no_version:
  let said = refusal("v", "author = \"x\"\n")
  doAssert said == "nimDeflate.nimble gives no version",
    "a nimble file without a version was accepted: " & said
