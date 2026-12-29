## Guard test: the pages people and coding agents read (README.md and docs/) are true. It fails when
## a link leads to a missing file or heading, when a page is unreachable, when README.md grows past
## `ReadmeLines` or does not lead to docs/index.md, when docs/api.md is not what `nim apidoc` writes,
## when an example does not compile and run, and when the table under
## "## The wrong decoder" in docs/limits.md is missing, has another shape,
## names an unknown word, or disagrees with the decoders.
##
## Each fenced Nim example compiles and runs in its own empty folder. Mark a snippet
## that is part of an example as ```nim fragment. Anything else after `nim` on a
## fence, a mark or a word, fails with the page name. A longer word such as `nimble`
## is another language.
##
## Breaking a link, unlinking a page, changing api.md, or making a Nim example
## fail to compile or fail an assertion made this test fail. Tilde and spaced
## fences also ran, and an example without its own import failed to compile.
## Changing a fence to ```nim extra, ```nim,extra or ```nim fragment more made this
## test fail with the page name.
## Catching the fence's assertion under `nim asan` leaked the strings `blockKind`
## built (LeakSanitizer: 608 bytes in 8 objects). A Defect ends the program, so the
## check stays for an ordinary run and is left out when `nimDeflateSanitize` is defined.
## Removing the heading assertion made the missing-heading checks fail.
## Counting a trailing line end as its own line failed a README of exactly 150 lines.
## Changing the zlib row's raw cell from `isBadStored` to `isBadHeader` failed
## "zlib read as inflateRaw gave isBadStored, the page says isBadHeader".
## Swapping the inflate and inflateRaw cells failed
## "raw read as inflateRaw gave isOk, the page says isBadHeader".
## Dropping the table failed "docs/limits.md has no table under \"## The wrong decoder\"".
## Dropping a row failed "the wrong decoder table has another shape".
## An unknown first word failed "the wrong decoder table has an unknown word: zip".

import std/[algorithm, os, osproc, sequtils, sets, strutils, tables, tempfiles]
from std/unicode import Rune, `$`, `==`, isAlpha, runes, size, toLower
import nimDeflate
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

proc cellsOf(line: string): seq[string] =
  ## The cells of a Markdown table row, with the empty ends from a leading bar dropped.
  let parts = line.split('|')
  var first = 0
  var last = parts.high
  if parts.len > 0 and parts[0].strip.len == 0:
    first = 1
  if last >= first and parts[last].strip.len == 0:
    dec last
  for i in first .. last:
    result.add parts[i].strip

proc wordsOf(cell: string): seq[string] =
  var word = ""
  for c in cell:
    if c in Letters + Digits + {'_'}:
      word.add c
    elif word.len > 0:
      result.add word
      word.setLen 0
  if word.len > 0:
    result.add word

proc isRule(cells: seq[string]): bool =
  result = cells.len > 0
  for cell in cells:
    var dashes = cell.len > 0
    for c in cell:
      if c notin {'-', ':'}:
        dashes = false
    if not dashes:
      result = false

proc tableAfter(page, heading: string): seq[seq[string]] =
  ## The first table after `heading`, or none when that heading or its table is missing.
  var seenHeading = false
  var seenRow = false
  for line in page.splitLines:
    let bare = line.strip
    if not seenHeading:
      if bare == heading:
        seenHeading = true
    elif bare.startsWith("|"):
      seenRow = true
      result.add cellsOf(bare)
    elif seenRow or bare.startsWith("#"):
      break

proc decoderOf(head: string): tuple[known: bool, format: DeflateFormat] =
  ## The decoder a column head names, when every decoder word in it is the same one.
  result = (known: false, format: dfRaw)
  var format = dfRaw
  var count = 0
  for word in wordsOf(head):
    var matched = false
    var which = dfRaw
    if word in ["inflateRaw", "inflateRawInto"]:
      matched = true
      which = dfRaw
    elif word in ["inflate", "inflateInto"]:
      matched = true
      which = dfZlib
    elif word in ["gunzip", "gunzipInto"]:
      matched = true
      which = dfGzip
    if matched:
      if count == 0:
        format = which
      elif which != format:
        count = -1
      if count >= 0:
        inc count
  if count > 0:
    result = (known: true, format: format)

proc inputOf(word: string): tuple[known: bool, format: DeflateFormat] =
  if word == "raw":
    result = (known: true, format: dfRaw)
  elif word == "zlib":
    result = (known: true, format: dfZlib)
  elif word == "gzip":
    result = (known: true, format: dfGzip)
  else:
    result = (known: false, format: dfRaw)

proc statusOf(cell: string): tuple[known: bool, status: InflateStatus] =
  let word = cell.strip(chars = {' ', '`'})
  if word == "decodes":
    result = (known: true, status: isOk)
  else:
    try:
      result = (known: true, status: parseEnum[InflateStatus](word))
    except ValueError:
      result = (known: false, status: isOk)

proc readWrongDecoder(
    page: string
): array[DeflateFormat, array[DeflateFormat, InflateStatus]] =
  ## Rows by their first word, columns by the decoder named in the head.
  const Heading = "## The wrong decoder"
  let rows = tableAfter(page, Heading)
  doAssert rows.len > 0, "docs/limits.md has no table under \"" & Heading & "\"."
  var sameWidth = true
  for row in rows:
    if row.len != 4:
      sameWidth = false
  doAssert rows.len == 5 and sameWidth and isRule(rows[1]),
    "the wrong decoder table has another shape."
  var label = -1
  var columns: array[DeflateFormat, int]
  var seenDecoder: set[DeflateFormat]
  for i, head in rows[0]:
    let named = decoderOf(head)
    if named.known:
      doAssert named.format notin seenDecoder,
        "the wrong decoder table has another shape."
      seenDecoder.incl named.format
      columns[named.format] = i
    else:
      doAssert label < 0, "the wrong decoder table has an unknown word: " & head
      label = i
  doAssert label >= 0 and seenDecoder.card == 3,
    "the wrong decoder table has another shape."
  var seenInput: set[DeflateFormat]
  for row in rows[2 .. ^1]:
    let words = row[label].splitWhitespace
    doAssert words.len > 0, "the wrong decoder table has another shape."
    let input = inputOf(words[0])
    doAssert input.known, "the wrong decoder table has an unknown word: " & words[0]
    doAssert input.format notin seenInput, "the wrong decoder table has another shape."
    seenInput.incl input.format
    for format in DeflateFormat:
      let cell = row[columns[format]]
      let got = statusOf(cell)
      doAssert got.known, "the wrong decoder table has an unknown word: " & cell.strip
      result[input.format][format] = got.status
  doAssert seenInput.card == 3, "the wrong decoder table has another shape."

proc checkWrongDecoder(root: string) =
  ## Each stream in the table, whole, into a buffer and by `feed`, and the words of a refusal.
  const
    Text = "hello, hello"
    Limit = 100
    Suffix = ", or this is the wrong decoder for the data (raw Deflate, zlib or gzip)"
    InputWord: array[DeflateFormat, string] = ["raw", "zlib", "gzip"]
    DecoderWord: array[DeflateFormat, string] = ["inflateRaw", "inflate", "gunzip"]
  let table = readWrongDecoder(readFile(root / "docs" / "limits.md"))
  let streams: array[DeflateFormat, seq[byte]] =
    [deflateRaw(Text), deflate(Text), gzip(Text)]
  for input, packed in streams:
    for format, expected in table[input]:
      var dst: array[Text.len, byte]
      let (whole, into) =
        case format
        of dfRaw:
          (inflateRaw(packed, Limit).status, inflateRawInto(packed, dst).status)
        of dfZlib:
          (inflate(packed, Limit).status, inflateInto(packed, dst).status)
        of dfGzip:
          (gunzip(packed, Limit).status, gunzipInto(packed, dst).status)
      var s = initInflater(format, Limit)
      var pos = 0
      var fed = default(FeedResult)
      while fed.state != fsDone:
        # One byte a call, so that a header arrives in pieces.
        let last = min(pos, packed.high)
        fed = s.feed(packed.toOpenArray(pos, last), dst, final = last == packed.high)
        pos += fed.consumed
      let name = InputWord[input] & " read as " & DecoderWord[format]
      doAssert whole == expected,
        name & " gave " & $whole & ", the page says " & $expected & "."
      doAssert into == expected,
        name & " into a buffer gave " & $into & ", the page says " & $expected & "."
      doAssert fed.status == expected,
        name & " by feed gave " & $fed.status & ", the page says " & $expected & "."
  for status in InflateStatus:
    let says = Suffix in describe(status)
    doAssert says == (status in {isBadHeader, isBadBlockType, isBadStored}),
      $status & ": " & describe(status)

proc main*() =
  let root = currentSourcePath().parentDir.parentDir
  let readme = root / "README.md"
  let index = root / "docs" / "index.md"
  var pages = @[readme]
  for page in walkDirRec(root / "docs"):
    if page.endsWith(".md"):
      pages.add page
  pages.sort
  checkWrongDecoder(root)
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

  when not defined(windows): # The compiler words some effects by platform.
    doAssert readFile(root / "docs" / "api.md").replace("\r\n", "\n") == apiText(root),
      "docs/api.md is out of date: run `nim apidoc`"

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
