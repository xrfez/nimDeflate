## Guard test: CI's `container` job builds the image and runs the whole suite in it, so a missing
## package or tool fails there; this test checks versions, CI installs and the complete README link.
## Of CI's jobs, `linux-floor` uses the oldest Nim nimDeflate.nimble accepts, `linux-devel` uses
## devel, and every other job the container's Nim. README.md's `Requires Nim` line names that floor.
## A line of ci.yml that ends in `# container: not needed` is left out: a job the container
## does not do.
## Every file is read through `page`, so a checkout with CRLF line ends passes too.
## It catches another Nim, another nph, a missing CI package, the gcc-multilib exemption removed,
## the README link changed, another floor in the README's `Requires Nim` line, no command of ci.yml
## that runs `docker build` on the folder, and no `safe.directory` for git before USER (a
## repository on a Windows drive).
## Seen to fail: without the `docker build` command, "no job of ci.yml runs `docker build` on
## contrib/devcontainer"; without the git line, "the Dockerfile does not mark a repository as safe
## for git before USER". With README.md saying `Requires Nim 2.4.4` (the floor is 2.2.0), without
## the README check, "README.md says Requires Nim 2.4.4" failed.
## With another floor in nimDeflate.nimble or in `linux-floor`, "ci.yml job linux-floor uses
## Nim"; without that job, "ci.yml has no job linux-floor on the oldest Nim"; with devel or the
## floor in another job, or another Nim in `linux-devel`, "ci.yml job ... uses Nim".

import std/[os, strutils]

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
  ## README.md says the same oldest Nim as the nimble file.
  var said = ""
  for line in readme.splitLines:
    if line.startsWith("Requires Nim "):
      said = line.split(' ')[2]
  doAssert said.len > 0, "README.md has no `Requires Nim ...` line"
  doAssert said == floor,
    "README.md says Requires Nim " & said & ", the floor of nimDeflate.nimble is " &
      floor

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

proc checkNimVersions(ci, nim, floor: string) =
  ## Every job of `ci` uses `nim`, the container's, except the two named for another.
  var job = ""
  var pinned: seq[string]
  for line in ci.splitLines:
    # A job's name is the only key two spaces deep under `jobs`.
    if line.len > 2 and line.startsWith("  ") and line[2] notin {' ', '#'}:
      job = line.strip.split(':')[0]
    let at = line.find("nim-version:")
    if at >= 0:
      let version =
        line[at + "nim-version:".len .. ^1].strip(chars = {' ', '\'', '"', '}'})
      let wanted =
        case job
        of "linux-floor": floor
        of "linux-devel": "devel"
        else: nim
      doAssert version == wanted,
        "ci.yml job " & job & " uses Nim " & version & ", not " & wanted
      pinned.add job
  doAssert "linux-floor" in pinned, "ci.yml has no job linux-floor on the oldest Nim"

proc main() =
  let root = currentSourcePath().parentDir.parentDir
  let folder = root / "contrib" / "devcontainer"
  let dockerfile = page(folder / "Dockerfile")
  let ci = page(root / ".github" / "workflows" / "ci.yml")

  var nim, nph = ""
  for line in dockerfile.splitLines:
    if line.startsWith("ARG NIM_VERSION="):
      nim = line.split('=')[1].strip
    elif line.startsWith("ARG NPH_VERSION="):
      nph = line.split('=')[1].strip
  doAssert nim.len > 0, "the Dockerfile has no ARG NIM_VERSION"
  doAssert nph.len > 0, "the Dockerfile has no ARG NPH_VERSION"
  doAssert "nph/releases/download/v" & nph & "/" in ci,
    "ci.yml does not use nph " & nph & ", the Dockerfile does"
  let nimble = page(root / "nimDeflate.nimble")
  checkNimVersions(ci, nim, nimble.nimbleFloor)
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
