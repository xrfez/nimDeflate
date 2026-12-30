## Writes docs/api.md with the signature and doc comment of every symbol
## `import nimDeflate` brings in. Run `nim apidoc` after changing the doc comments.
## Requires Nim 2.4 or newer for raw doc comments. tests/tpages.nim checks the page.
##
##   nim apidoc          # or: nim r tools/apidoc.nim
##
## What is public is read from the `export` statements of src/nimDeflate.nim: whole modules, modules
## with `except`, and single symbols from their exporting modules.

import std/[algorithm, json, os, osproc, sequtils, strutils, tables, tempfiles]

const Main = "nimDeflate"

type Exported = object
  modules: OrderedTable[string, seq[string]]
    ## path below src/ → the names it leaves out
  symbols: seq[tuple[modulePath, name: string]]
    ## Path below src/ when the export names a module, and the symbol name.

proc statements(source, keyword: string): seq[string] =
  ## Each top-level `keyword` statement of `source` on one line, without the keyword.
  var open = false
  for raw in source.splitLines:
    let line = raw.split('#')[0]
    if line == keyword or line.startsWith(keyword & " "):
      result.add line[keyword.len .. ^1].strip
      open = true
    elif open and line.startsWith(" ") and line.strip.len > 0:
      result[^1].add " " & line.strip
    elif line.strip.len > 0:
      open = false

proc imported(source: string): Table[string, string] =
  ## Each module `source` imports, by the name it has there: `import a/[b, c as d]` gives
  ## b → a/b and d → a/c.
  for text in source.statements("import"):
    var folder = ""
    for part in text.replace("[", "[,").split(','):
      let item = part.strip
      if item.endsWith("["):
        folder = item[0 .. ^2]
        continue
      let words = item.strip(chars = {']', ' '}).split(" as ")
      if words[0].len > 0:
        let path = (folder & words[0].strip).replace(" ", "").replace("./", "")
        result[words[^1].strip.split('/')[^1]] = path
      if item.endsWith("]"):
        folder = ""

proc exported(source: string): Exported =
  let modules = source.imported
  for text in source.statements("export"):
    let halves = text.split(" except ")
    let left =
      if halves.len == 2:
        halves[1].split(',').mapIt(it.strip)
      else:
        @[]
    for name in halves[0].split(','):
      let parts = name.strip.split('.', maxsplit = 1)
      let last = parts[^1].strip(chars = {'`'})
      if parts.len == 2:
        result.symbols.add (modules.getOrDefault(parts[0].strip), last)
      elif last in modules:
        result.modules[modules[last]] = left
      else:
        result.symbols.add ("", last)

proc signature(entry: JsonNode): (string, string) =
  ## The declaration without the compiler's notes on effects, and what it raises, in words.
  var code = entry["code"].getStr.strip
  if entry["type"].getStr notin ["skType", "skConst", "skVar", "skLet"]:
    let pragma = code.rfind("{.")
    if pragma > 0:
      let effects = code[pragma .. ^1].splitWhitespace.join(" ")
      let at = effects.find("raises: [")
      if at >= 0:
        let what = effects[at + "raises: [".len .. ^1].split(']')[0]
        result[1] =
          if what.len == 0:
            "Raises nothing."
          else:
            "Raises: " & what & "."
      code = code[0 ..< pragma].strip
  result[0] = code

proc commentInSource(source: seq[string], first: int): string =
  ## The doc comment below the declaration that begins at line `first`. `nim jsondoc` (2.4.4) has none
  ## for a routine that returns `lent` or `var` and whose body is one expression.
  for i in first - 1 ..< source.high:
    let line = source[i].strip
    # A line no deeper than the first is the next declaration, whose comment is not this one's.
    if i >= first and source[i].indentation <= source[first - 1].indentation and
        not line.startsWith(")"):
      return
    if line.endsWith("="):
      for next in source[i + 1 .. ^1]:
        let text = next.strip
        if not text.startsWith("##") or text.startsWith("##["):
          break
        result.add text[(if text.startsWith("## "): 3 else: 2) .. ^1] & "\n"
      # Only line ends: the first line may be an indented list item.
      return result.strip(chars = Newlines)

proc section(
    title: string, entries: seq[JsonNode], source: seq[string], missing: var seq[string]
): string =
  if entries.len == 0:
    return
  result = "\n## " & title & "\n"
  for entry in entries:
    let (code, raises) = entry.signature
    let name = entry["name"].getStr.strip(chars = {'`'})
    result.add "\n### `" & name & "`\n\n```nim fragment\n" & code & "\n```\n"
    var description = entry{"description"}.getStr
    if description.isEmptyOrWhitespace and
        entry["type"].getStr notin ["skType", "skConst"]:
      description = source.commentInSource(entry["line"].getInt)
    if description.isEmptyOrWhitespace:
      missing.add title & "." & name
    else:
      result.add "\n" & description & "\n"
    if raises.len > 0:
      result.add "\n" & raises & "\n"

proc apiText*(root: string): string =
  ## The text of docs/api.md for the project at `root`.
  ## Raises `ValueError` listing any public symbols that lack doc comments.
  let main = root / "src" / Main.addFileExt("nim")
  let source = readFile(main)
  let public = source.exported
  let imports = toSeq(source.imported.values)
  let scratch = createTempDir(Main & "-apidoc-", "")
  defer:
    removeDir(scratch)
  let (output, code) = execCmdEx(
    quoteShellCommand(
      [
        getCurrentCompilerExe(),
        "jsondoc",
        "--raw",
        "--project",
        "--docCmd:skip",
        "--hints:off",
        "--warnings:off",
        "--nimcache:" & scratch / "cache",
        "--outdir:" & scratch / "json",
        main,
      ]
    ),
    workingDir = root,
  )
  doAssert code == 0, "nim jsondoc failed:\n" & output

  result =
    "# " & Main & ": the API\n\nEverything `import " & Main &
    "` gives you. Run `nim apidoc` to regenerate this page from the doc comments in `src/`.\n" &
    "The public API is what `import " & Main & "` exposes, and the modules under `" &
    Main & "/...` can change or move in any release.\n" &
    "For guides and examples, start at [index.md](index.md).\n"

  proc hasSymbol(path, name: string): bool =
    let file = scratch / "json" / path.addFileExt("json")
    fileExists(file) and
      parseFile(file){"entries"}.getElems.anyIt(
        it["name"].getStr.strip(chars = {'`'}) == name
      )

  proc single(title, name: string): bool =
    # For bare exports, prefer the main module's direct imports over transitive ones.
    (title, name) in public.symbols or (
      title notin public.modules and ("", name) in public.symbols and
      (title in imports or not imports.anyIt(it.hasSymbol(name)))
    )

  var sections: Table[string, string]
  var missing: seq[string]
  for path in walkDirRec(scratch / "json"):
    if not path.endsWith(".json") or path.extractFilename == "theindex.json":
      continue
    let title =
      path.relativePath(scratch / "json").changeFileExt("").replace(DirSep, '/')
    var chosen: seq[JsonNode]
    for entry in parseFile(path){"entries"}.getElems:
      let name = entry["name"].getStr.strip(chars = {'`'})
      let whole = title in public.modules and name notin public.modules[title]
      if title == Main or whole or single(title, name):
        chosen.add entry
    let file = root / "src" / title.addFileExt("nim")
    let source =
      if chosen.len > 0 and fileExists(file):
        readFile(file).splitLines
      else:
        @[]
    sections[title] = section(title, chosen, source, missing)
  if missing.len > 0:
    missing.sort
    raise newException(ValueError, "Missing doc comments for:\n" & missing.join("\n"))
  var titles = toSeq(sections.keys)
  titles.sort
  for title in titles:
    result.add sections[title]

when isMainModule:
  let root = currentSourcePath().parentDir.parentDir
  createDir(root / "docs")
  writeFile(root / "docs" / "api.md", apiText(root))
  echo "docs/api.md written"
