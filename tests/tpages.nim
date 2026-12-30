## Guard test: the pages people and coding agents read (README.md and docs/) are true. It fails when
## a link leads to a missing file or heading, when a page is unreachable, when README.md grows past
## `ReadmeLines` or does not lead to docs/index.md, when docs/api.md is not what `nim apidoc` writes,
## and when an example does not compile and run.
##
## Each fenced Nim example compiles and runs in its own empty folder. Mark a snippet
## that is part of an example as ```nim fragment. Anything else after `nim` on a
## fence, a mark or a word, fails with the page name. A longer word such as `nimble`
## is another language.
##
## Breaking a link, unlinking a page, changing api.md, or making a Nim example
## fail to compile or fail an assertion made this test fail. Tilde and spaced
## fences also ran, and an example without its own import failed to compile.
## Changing a public doc comment without regenerating api.md failed the page comparison.
## Changing a fence to ```nim extra, ```nim,extra or ```nim fragment more made this
## test fail with the page name.
## Catching the fence's assertion under `nim asan` leaked the strings `blockKind`
## built (LeakSanitizer: 608 bytes in 8 objects). A Defect ends the program, so the
## check stays for an ordinary run and is left out when `nimDeflateSanitize` is defined.
## Removing the `commentInSource` call made apiText report `first` and `steps` of the planted module as
## undocumented. Removing its stop at the next declaration gave `bare` the comment of the routine below,
## so apiText raised nothing for it. Stripping all of a comment's leading space lost a list's indentation.
## Removing the heading assertion made the missing-heading checks fail.
## Counting a trailing line end as its own line failed a README of exactly 150 lines.

import std/[algorithm, os, osproc, sequtils, sets, strutils, tables, tempfiles]
from std/unicode import Rune, `$`, `==`, isAlpha, runes, size, toLower
import ../tools/apidoc

const
  ReadmeLines = 150
  Alphanumeric = Letters + Digits

type Place = enum
  text ## an ordinary line
  fence ## the line that opens or closes a code block
  code ## a line of a block that is no whole Nim example
  example ## a line of a whole Nim example

proc blockKind(page: string, info: openArray[string]): Place =
  ## What the lines of a block are, from the words `info` after its opening mark.
  result = code
  if info.len > 0:
    let language = info[0].toLowerAscii
    if language.startsWith("nim") and
        (language.len == 3 or language[3] notin Alphanumeric):
      let extra = info[1 .. ^1].join(" ")
      doAssert language == "nim" and extra in ["", "fragment"],
        "In " & page & ", a Nim fence is `nim` or `nim fragment`, not " & $info
      if extra.len == 0:
        result = example

iterator places(page: string): (Place, string) =
  ## Each line of `page` with where it stands. A block opens with three or more backticks or
  ## tildes and closes with at least as many of the same; its first word is the language.
  var open = ""
  var inside = text
  for line in readFile(page).splitLines:
    let bare = line.strip
    var mark = ""
    if bare.startsWith("```") or bare.startsWith("~~~"):
      mark =
        bare[0].repeat(bare.len - bare.strip(trailing = false, chars = {bare[0]}).len)
    let info = bare[mark.len .. ^1].splitWhitespace
    if open.len == 0 and mark.len > 0:
      open = mark
      inside = page.blockKind(info)
      yield (fence, line)
    elif open.len > 0 and mark.startsWith(open) and info.len == 0:
      open = ""
      yield (fence, line)
    elif open.len > 0:
      yield (inside, line)
    else:
      yield (text, line)

proc links(page: string): seq[string] =
  ## The local Markdown link destinations of `page`, including headings, outside code blocks.
  for place, line in page.places:
    if place != text:
      continue
    var at = line.find("](")
    while at >= 0:
      let stop = line.find(')', at)
      if stop < 0:
        break
      let target = line[at + 2 ..< stop]
      let separator = target.find({':', '#'})
      if target.len > 0 and (separator < 0 or target[separator] == '#'):
        result.add target
      at = line.find("](", stop)

proc headings(page: string): HashSet[string] =
  ## Repository heading IDs use lowercase, hyphens for spaces, and numeric suffixes for repeats.
  var seen: CountTable[string]
  for place, line in page.places:
    if place == text:
      let title = line.strip(trailing = false, chars = {'#'})
      if title.len < line.len and title.startsWith(" "):
        var name = ""
        for letter in title.strip.runes:
          if letter == Rune(' '):
            name.add '-'
          elif letter.isAlpha or letter.size > 1 or char(letter) in Digits + {'-', '_'}:
            name.add $letter.toLower
        let count = seen[name]
        result.incl(
          if count == 0:
            name
          else:
            name & "-" & $count
        )
        seen.inc name

proc checkLink(root, page, link: string) =
  let parts = link.split('#', maxsplit = 1)
  let target =
    if parts[0].len == 0:
      page
    else:
      page.parentDir / parts[0]
  doAssert fileExists(target) or dirExists(target),
    page.relativePath(root) & " links to " & link & ", which is not there"
  if parts.len == 2 and target.endsWith(".md"):
    doAssert parts[1] in target.headings,
      page.relativePath(root) & " links to " & link & ", a heading that is not there"

iterator examples(page: string): string =
  ## Each complete example is a separate Nim program.
  var program = ""
  var before = text
  for place, line in page.places:
    if place == example:
      program.add line & "\n"
    elif before == example:
      yield program
      program.setLen 0
    before = place
  if before == example:
    yield program

proc checkLinks(root, index: string, pages: seq[string]) =
  for page in pages:
    for link in page.links:
      checkLink(root, page, link)

  var reached = [index].toHashSet
  var next = @[index]
  while next.len > 0:
    let page = next.pop
    for link in page.links:
      let target = normalizedPath(page.parentDir / link.split('#', maxsplit = 1)[0])
      if target.endsWith(".md") and fileExists(target) and
          not reached.containsOrIncl(target):
        next.add target
  for page in pages:
    doAssert page == root / "README.md" or page in reached,
      page.relativePath(root) & " cannot be reached from docs/index.md"

proc checkExamples(root: string, pages: seq[string]) =
  # The dependencies, as nim.cfg gives them.
  var paths = @["--path:" & root / "src"]
  for line in lines(root / "nim.cfg"):
    if line.startsWith("--path:"):
      paths.add "--path:" & root / line["--path:".len .. ^1].strip(chars = {'"', ' '})

  let scratch = createTempDir("nimDeflate-pages-", "")
  defer:
    removeDir(scratch)
  for i, page in pages:
    var number = 0
    for program in page.examples:
      inc number
      let exampleDir = scratch / ($i & "-" & $number)
      let runDir = exampleDir / "run"
      createDir(runDir)
      let file = exampleDir / "example.nim"
      writeFile(file, program)
      let (output, code) = execCmdEx(
        quoteShellCommand(
          @[getCurrentCompilerExe(), "r", "--hints:off", "--warnings:off"] & paths &
            @["--nimcache:" & exampleDir / "cache", file]
        ),
        workingDir = runDir,
      )
      doAssert code == 0,
        "example " & $number & " of " & page.relativePath(root) & " fails:\n" & output
    if page == root / "README.md":
      doAssert number > 0, "README.md has no example"

proc checkSourceComments() =
  ## Comments `jsondoc` leaves out are read from the source, and only from below their own routine.
  let root = createTempDir("tpages-apidoc-", "")
  defer:
    removeDir(root)
  createDir(root / "src")
  let main = root / "src" / "nimDeflate.nim"
  const documented = """
func first*(x: var seq[int]): var int =
  ## Returns the first.
  x[0]

func steps*(
    x: var seq[int]
): var int =
  ##   1. Takes the first.
  ##   2. Returns it.
  x[0]
"""
  writeFile(main, documented)
  let page = apiText(root)
  doAssert "\nReturns the first.\n\nRaises nothing.\n" in page, page
  doAssert "\n  1. Takes the first.\n  2. Returns it.\n" in page, page

  writeFile(
    main,
    documented & """

func bare*(x: var seq[int]): var int = x[0]
func next*(x: var seq[int]): var int =
  ## Returns the next.
  x[1]

func boxed*(x: var seq[int]): var int =
  ##[ A block comment is not read. ]##
  x[0]
""",
  )
  var message = ""
  try:
    discard apiText(root)
  except ValueError as error:
    message = error.msg
  doAssert message == "Missing doc comments for:\nnimDeflate.bare\nnimDeflate.boxed",
    message

proc main*() =
  let root = currentSourcePath().parentDir.parentDir
  let readme = root / "README.md"
  let index = root / "docs" / "index.md"
  var pages = @[readme]
  for page in walkDirRec(root / "docs"):
    if page.endsWith(".md"):
      pages.add page
  pages.sort
  doAssertRaises(AssertionDefect):
    checkLink(root, index, "limits.md#no-such-heading")
  doAssertRaises(AssertionDefect):
    checkLink(root, index, "#no-such-heading")
  checkLinks(root, index, pages)

  let text = readFile(readme)
  doAssert text.countLines - ord(text.endsWith('\n')) <= ReadmeLines,
    "README.md has over " & $ReadmeLines & " lines: move detail to docs/"
  doAssert readme.links.anyIt(it.split('#', maxsplit = 1)[0] == "docs/index.md"),
    "README.md does not lead to docs/index.md"

  # Nim 2.2 lacks `jsondoc --raw`. The compiler words some effects by platform.
  when (NimMajor, NimMinor) >= (2, 4) and not defined(windows):
    doAssert readFile(root / "docs" / "api.md").replace("\r\n", "\n") == apiText(root),
      "docs/api.md is out of date: run `nim apidoc`"
    checkSourceComments()

  # Catching AssertionDefect does not destroy blockKind's strings. `nim asan`
  # defines nimDeflateSanitize; an ordinary run still checks the refusal.
  when not defined(nimDeflateSanitize):
    doAssertRaises(AssertionDefect):
      discard blockKind("fixture", ["nim,extra"])
    doAssertRaises(AssertionDefect):
      discard blockKind("fixture", ["nim", "fragment", "more"])
  checkExamples(root, pages)

when isMainModule:
  main()
