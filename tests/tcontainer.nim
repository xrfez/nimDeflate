## Guard test: CI's `container` job builds the image and runs the whole suite in it, so a missing
## package or tool fails there; this test checks versions, CI installs and the complete README link.
## Of CI's jobs, `linux-floor` uses the oldest Nim nimDeflate.nimble accepts, `linux-devel` uses
## devel, and every other job the container's Nim; so does release.yml. All but `linux-devel` get it
## from .github/actions/nim, whose version, release, addresses and checksums are the Dockerfile's,
## also those only one of the two uses. The checksums of macOS and of Nim 2.2.0 stand in action.yml
## alone and are compared with nothing here. That a checksum is the one of the file, CI's
## downloads prove for the place they came from: GitHub is asked only when nim-lang.org fails. No CI
## job downloads the archive for Linux on arm64 (the action has no case for it, and the container
## runs on x64 ubuntu-latest), so nothing here proves that checksum. Wherever README.md says
## `Requires Nim`, that floor is the next word.
## A line of ci.yml that ends in `# container: not needed` is left out: a job the container
## does not do.
## Every file is read through `page`, so a checkout with CRLF line ends passes too.
## It catches another Nim, another nph, a missing CI package, the gcc-multilib exemption removed,
## the README link changed, another floor or none after `Requires Nim` in the README, a job that
## gets Nim another way or not at all, no command of ci.yml that runs `docker build` on the folder,
## and no `safe.directory` for git before USER (a repository on a Windows drive).
## Seen to fail: without the `docker build` command, "no job of ci.yml runs `docker build` on
## contrib/devcontainer"; without the git line, "the Dockerfile does not mark a repository as safe
## for git before USER". With README.md saying `Requires Nim 2.4.4` (the floor is 2.2.0),
## "README.md has `2.4.4` after `Requires Nim`", and with `Requires Nim.` added to it, "README.md
## has `.` after `Requires Nim`"; without the README check, the test passes both.
## In ci.yml and release.yml: setup-nim-action or an address of nim-lang.org in a job other than
## `linux-devel`, "gets Nim another way"; no action in a job, "uses .github/actions/nim 0 times";
## another version in a job, or another in `linux-floor`, "asks for Nim"; a cache key without the
## version, "has a cache key without the version"; the action without `id: nim` before such a key,
## "reads the version of a step `nim` it does not have"; no `linux-floor`, "ci.yml has no job
## linux-floor on the oldest Nim"; another Nim in `linux-devel`, "does not use devel".
## In action.yml: another default version, "action.yml has Nim"; the floor of nimDeflate.nimble not
## listed, "does not list Nim", or without its checksum, "has no checksum of Nim".
## In action.yml or the Dockerfile: one digit changed in the release or a checksum, "action.yml has
## `...`, the Dockerfile `...`"; a digit too many or too few, "has no SHA-256"; an ARG gone, "the
## Dockerfile has no ARG"; one address changed, "action.yml gets Nim from"; one of the two gone from
## the Dockerfile, "does not name two places".

import std/[algorithm, os, strutils]

proc page(path: string): string =
  ## The file with LF line ends, whatever the checkout made of them.
  readFile(path).replace("\r\n", "\n")

proc nimbleFloor(nimble: string): string =
  ## The version named by `requires "nim >= ..."` in the nimble file.
  for line in nimble.splitLines:
    if line.startsWith("requires \"nim >= "):
      result = line.split(">= ")[1].strip(chars = {'"'})
  doAssert result.len > 0, "nimDeflate.nimble has no `requires \"nim >= ...\"`"

proc checkReadmeFloor(readme, floor: string) =
  ## The word after every `Requires Nim` of README.md, on the same line or the next, is the floor
  ## of the nimble file. A full stop or comma may follow it.
  var found = false
  for after in readme.splitWhitespace.join(" ").split("Requires Nim")[1 .. ^1]:
    if not after.startsWith("ble"): # `Requires Nimble` is about another program
      let word = after.strip.split(' ')[0]
      doAssert word.strip(leading = false, chars = {'.', ','}) == floor,
        "README.md has `" & word &
          "` after `Requires Nim`, the floor of nimDeflate.nimble is " & floor
      found = true
  doAssert found, "README.md does not say `Requires Nim ...`"

proc installed(text: string): seq[string] =
  ## The packages of every `apt-get install` and `apt install` in `text`, with options before or
  ## after `install`, continuation lines included and comments left out.
  for line in text.replace("\\\n", " ").splitLines:
    if "# container: not needed" notin line:
      for command in line.multiReplace(("&&", ";"), ("|", ";")).split(';'):
        var manager, install = false
        for word in command.splitWhitespace:
          if word.startsWith("#"):
            break
          elif install and not word.startsWith("-"):
            result.add word
          elif word in ["apt", "apt-get"]:
            manager = true
          elif manager and word == "install":
            install = true

const
  Action = "uses: ./.github/actions/nim"
  DefaultNim = "the default"
  ActionVersion = "${{ steps.nim.outputs.version }}"
  OtherWays =
    ["setup-nim", "nim-version", "nim-lang", "nimlang", "nightlies", "choosenim"]

proc setting(text, start: string): string =
  ## What follows `start` on the first line that begins with it, indented or not, without quotes;
  ## else "".
  result = ""
  for line in text.splitLines:
    let entry = line.strip
    if entry.startsWith(start):
      result = entry[start.len .. ^1].strip(chars = {' ', '\'', '"'})
      break

proc addresses(text: string): seq[string] =
  ## The quoted addresses `text` gets an archive of Nim from, sorted.
  result = @[]
  for part in text.split('"'):
    if part.startsWith("https://") and "/nim-${NIM_VERSION}" in part:
      result.add part
  result.sort

proc settingsOf(action, version: string): string =
  ## The lines action.yml has for `version`: a branch of its `case`, up to `;;`.
  let parts = action.split("\n          " & version & ")\n")
  doAssert parts.len == 2, ".github/actions/nim/action.yml does not list Nim " & version
  result = parts[1].split(";;")[0]

proc checkChecksums(name, text: string) =
  ## Each `NIM_SHA256_...` that `text` sets is 64 hexadecimal digits.
  for line in text.splitLines:
    let entry = line.strip
    if entry.startsWith("NIM_SHA256_") or entry.startsWith("ARG NIM_SHA256_"):
      let sum = entry.substr(entry.find('=') + 1)
      doAssert sum.len == 64 and sum.allCharsInSet(HexDigits),
        name & " has no SHA-256 in `" & entry & "`"

proc checkSources(action, dockerfile, floor: string) =
  ## The action gets the Dockerfile's Nim from the same two places, and knows the floor too.
  checkChecksums("action.yml", action)
  checkChecksums("the Dockerfile", dockerfile)
  let
    nim = dockerfile.setting("ARG NIM_VERSION=")
    default = action.setting("default: ")
  doAssert default == nim, "action.yml has Nim " & default & ", the Dockerfile " & nim
  let settings = action.settingsOf(nim)
  for name in [
    "NIM_NIGHTLY", "NIM_SHA256_LINUX_X64", "NIM_SHA256_LINUX_ARM64",
    "NIM_SHA256_WINDOWS_X64",
  ]:
    let
      here = dockerfile.setting("ARG " & name & "=")
      used = settings.setting(name & "=")
    doAssert here.len > 0, "the Dockerfile has no ARG " & name
    doAssert used == here,
      name & ": action.yml has `" & used & "`, the Dockerfile `" & here & "`"
  doAssert action.settingsOf(floor).setting("NIM_SHA256_LINUX_X64=").len > 0,
    "action.yml has no checksum of Nim " & floor & " for Linux"
  # Windows takes its archive from the same two places, under a name of its own at each.
  var expected = dockerfile.addresses
  doAssert expected.len == 2, "the Dockerfile does not name two places for Nim"
  for i in 0 .. 1:
    let ending = if "/nightlies/" in expected[i]: "-windows_x64.zip" else: "_x64.zip"
    expected.add expected[i].replace("-${a}.tar.xz", ending)
  expected.sort
  doAssert action.addresses == expected,
    "action.yml gets Nim from " & $action.addresses & ", the Dockerfile's are " &
      $expected

proc jobs(workflow: string): seq[tuple[name, body: string]] =
  ## The jobs of a workflow, without its comments.
  result = @[]
  for line in workflow.split("\njobs:\n")[1].splitLines:
    let code = line.split('#')[0].strip(leading = false)
    # A job's name is the only key two spaces deep under `jobs`.
    if code.len > 2 and code.startsWith("  ") and code[2] != ' ':
      result.add (code.strip(chars = {' ', ':'}), "")
    elif result.len > 0:
      result[^1].body.add code & "\n"

proc checkJob(where, body, version: string) =
  ## The job gets Nim from the action, asking for `version` (`DefaultNim`: for none), and in no
  ## other way. Its cache keys name the version the action reports.
  for way in OtherWays:
    doAssert way notin body, where & " gets Nim another way: `" & way & "`"
  var used = 0
  var id = ""
  for step in body.split("\n      - "):
    if Action in step:
      inc used
      id = step.setting("id: ")
      let at = step.find("version:")
      let asked =
        if at >= 0:
          step.substr(at + "version:".len).strip.split({'\n', '}'})[0].strip(
            chars = {' ', '\'', '"'}
          )
        else:
          DefaultNim
      doAssert asked == version,
        where & " asks for Nim `" & asked & "`, not `" & version & "`"
  doAssert used == 1, where & " uses .github/actions/nim " & $used & " times, not once"
  for line in body.splitLines:
    if "key" in line and "nimcache" in line:
      doAssert ActionVersion in line,
        where & " has a cache key without the version: " & line.strip
  if ActionVersion in body:
    doAssert id == "nim", where & " reads the version of a step `nim` it does not have"

proc checkJobs(ci, release, floor: string) =
  ## Every job uses the action, except the two that need another Nim or bring their own.
  var names: seq[string] = @[]
  for (name, body) in ci.jobs:
    let where = "ci.yml job " & name
    names.add name
    case name
    of "linux-devel":
      doAssert body.count("nim-version: 'devel'") == 1, where & " does not use devel"
    of "container":
      for way in OtherWays:
        doAssert way notin body, where & " gets Nim another way: `" & way & "`"
    of "linux-floor":
      checkJob(where, body, floor)
    else:
      checkJob(where, body, DefaultNim)
  doAssert "linux-floor" in names, "ci.yml has no job linux-floor on the oldest Nim"
  for (name, body) in release.jobs:
    checkJob("release.yml job " & name, body, DefaultNim)

proc main() =
  let root = currentSourcePath().parentDir.parentDir
  let folder = root / "contrib" / "devcontainer"
  let dockerfile = page(folder / "Dockerfile")
  let ci = page(root / ".github" / "workflows" / "ci.yml")

  let
    nim = dockerfile.setting("ARG NIM_VERSION=")
    nph = dockerfile.setting("ARG NPH_VERSION=")
  doAssert nim.len > 0, "the Dockerfile has no ARG NIM_VERSION"
  doAssert nph.len > 0, "the Dockerfile has no ARG NPH_VERSION"
  doAssert "nph/releases/download/v" & nph & "/" in ci,
    "ci.yml does not use nph " & nph & ", the Dockerfile does"
  let nimble = page(root / "nimDeflate.nimble")
  let action = page(root / ".github" / "actions" / "nim" / "action.yml")
  checkSources(action, dockerfile, nimble.nimbleFloor)
  let release = page(root / ".github" / "workflows" / "release.yml")
  checkJobs(ci, release, nimble.nimbleFloor)
  let readme = page(root / "README.md")
  checkReadmeFloor(readme, nimble.nimbleFloor)

  let there = dockerfile.installed
  for package in ci.installed:
    doAssert package in there, "CI installs " & package & ", the Dockerfile does not"

  doAssert nim in page(folder / "README.md"),
    "contrib/devcontainer/README.md does not name Nim " & nim
  doAssert "contrib/devcontainer/README.md" in readme,
    "README.md does not link contrib/devcontainer/README.md"
  var built = false
  for line in ci.splitLines:
    let command = line.split('#')[0]
    built = built or "docker build" in command and "contrib/devcontainer" in command
  doAssert built, "no job of ci.yml runs `docker build` on contrib/devcontainer"

  let asRoot = dockerfile.split("\nUSER ")[0]
  doAssert "\nRUN git config --system --add safe.directory '*'" in asRoot,
    "the Dockerfile does not mark a repository as safe for git before USER"

main()
