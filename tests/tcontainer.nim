## Guard test: CI's `container` job builds the image and runs the whole suite in it, so a missing
## package or tool fails there; this test checks versions, CI installs and the complete README link.
## A line of ci.yml that ends in `# container: not needed` is left out: a job the container
## does not do.
## It catches another Nim, another nph, a missing CI package, the gcc-multilib exemption removed,
## the README link changed, no command of ci.yml that runs `docker build` on the folder, and no
## `safe.directory` for git before USER (a repository on a Windows drive).

import std/[os, strutils]

proc installed(text: string): seq[string] =
  ## The packages of every `apt-get install` and `apt install` in `text`, with options before or
  ## after `install`, continuation lines included and comments left out.
  for line in text.replace("\r\n", "\n").replace("\\\n", " ").splitLines:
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

proc main() =
  let root = currentSourcePath().parentDir.parentDir
  let folder = root / "contrib" / "devcontainer"
  let dockerfile = readFile(folder / "Dockerfile")
  let ci = readFile(root / ".github" / "workflows" / "ci.yml")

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
  var seen = 0
  for line in ci.splitLines:
    let at = line.find("nim-version:")
    if at >= 0:
      let version =
        line[at + "nim-version:".len .. ^1].strip(chars = {' ', '\'', '"', '}'})
      doAssert version == nim, "ci.yml uses Nim " & version & ", the Dockerfile " & nim
      inc seen
  doAssert seen > 0, "ci.yml names no nim-version"

  let there = dockerfile.installed
  for package in ci.installed:
    doAssert package in there, "CI installs " & package & ", the Dockerfile does not"

  let ciCrlf =
    (ci & "\nsudo apt-get install -y git \\\nabsent-package").replace("\n", "\r\n")
  let thereCrlf = dockerfile.replace("\n", "\r\n").installed
  var missing: seq[string] = @[]
  for package in ciCrlf.installed:
    if package notin thereCrlf:
      missing.add package
  doAssert "absent-package" in missing,
    "a missing package in a CRLF continuation was not found"
  doAssert "git" notin missing,
    "git from a CRLF continuation was not found in the image"

  doAssert nim in readFile(folder / "README.md"),
    "contrib/devcontainer/README.md does not name Nim " & nim
  doAssert "contrib/devcontainer/README.md" in readFile(root / "README.md"),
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
