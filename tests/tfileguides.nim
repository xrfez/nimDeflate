## Run the large-file programs from their Markdown pages.
## The old programs created samples without arguments. Removing the usage check
## failed without arguments. Removing target refusal lost its diagnostic, sending
## final on the first read cut the input, ignoring the decoder status published a
## cut stream, and removing cleanup left a temporary directory behind.
## Skipping the current directory fallback broke bare names. Normalizing `..`
## before resolving a symlink chose the wrong parent for the temporary file.

import std/[assertions, os, osproc, sets, strutils, tempfiles]
import nimDeflate
from utils/guideexample import firstNimExample

const Root = currentSourcePath().parentDir.parentDir

proc build(dir, page, name: string): string =
  let source = dir / name.addFileExt("nim")
  writeFile(source, firstNimExample(Root / "docs/guide" / page))
  result = dir / name.addFileExt(ExeExt)
  let (output, code) = execCmdEx quoteShellCommand(
    @[getCurrentCompilerExe(), "c", "--hints:off", "--warnings:off"] &
      parseCmdLine(getEnv("NIM_TEST_FLAGS")) &
      @[
        "--path:" & Root / "src",
        "--nimcache:" & dir / "cache",
        "--out:" & result,
        source,
      ]
  )
  doAssert code == 0, output

proc run(
    program, dir: string, args: varargs[string]
): tuple[output: string, exitCode: int] =
  execCmdEx(quoteShellCommand(@[program] & @args), workingDir = dir)

proc entries(dir: string): HashSet[string] =
  for _, path in walkDir(dir, relative = true):
    result.incl(path)

proc checkUsage(program, dir: string) =
  let name = program.splitFile.name
  let (output, code) = run(program, dir)
  doAssert entries(dir).len == 0, name & " created files without arguments"
  doAssert code == 0, name & " failed without arguments\n" & output
  let lines = output.splitLines()
  doAssert lines.len == 2 and lines[1] == "" and
    lines[0].startsWith("Usage: " & name & " "),
    name & " did not print one line of usage"

proc checkRefusals(program, dir, source: string) =
  let original = readFile(dir / source)
  let before = entries(dir)
  for target in [source, "existing", "taken"]:
    let (output, code) = run(program, dir, source, target)
    doAssert code != 0 and ("target already exists: " & target) in output,
      program.splitFile.name & " did not refuse before opening target " & target & "\n" &
        output
  let (output, code) = run(program, dir, source, "missing" / "output")
  doAssert code != 0 and "missing" in output,
    "expected a target creation error\n" & output
  doAssert readFile(dir / source) == original, "source changed"
  doAssert readFile(dir / "existing") == "keep", "existing target changed"
  doAssert dirExists(dir / "taken"), "existing directory changed"
  doAssert entries(dir) == before, "a refused operation left files behind"

proc main() =
  let dir = createTempDir("nimDeflate-fileguides-", "")
  defer:
    removeDir(dir)
  let runDir = dir / "run"
  createDir(runDir)
  let pack = build(dir, "compress-large.md", "pack")
  let unpack = build(dir, "large-files.md", "unpack")
  checkUsage(pack, runDir)
  checkUsage(unpack, runDir)

  block roundTrip:
    let text = "one line of a large file\n".repeat(10_000)
    # Level 0 makes both the packed input and the decoded output take several reads.
    let stored = gzip(text, level = 0)
    writeFile(runDir / "stored.gz", stored)
    let original = readFile(runDir / "stored.gz")
    let decoded = run(unpack, runDir, "stored.gz", "source text")
    doAssert decoded.exitCode == 0,
      "unpack failed for a bare target name\n" & decoded.output
    doAssert readFile(runDir / "source text") == text, "unpack lost input across reads"
    let encoded = run(pack, runDir, "source text", "packed.gz")
    doAssert encoded.exitCode == 0,
      "pack failed for a bare target name\n" & encoded.output
    let checked = gunzip(readFile(runDir / "packed.gz"), limit = text.len)
    doAssert checked.ok and checked.toString == text, "pack lost input before EOF"
    doAssert readFile(runDir / "source text") == text, "pack changed its source"
    doAssert readFile(runDir / "stored.gz") == original, "unpack changed its source"
    doAssert entries(runDir) == ["stored.gz", "source text", "packed.gz"].toHashSet,
      "a successful operation left files behind"

    writeFile(runDir / "cut.gz", stored[0 ..< stored.len - 4])
    let before = entries(runDir)
    let cut = run(unpack, runDir, "cut.gz", "cut.txt")
    doAssert cut.exitCode != 0 and "isNoChecksum" in cut.output,
      "unpack accepted a missing checksum\n" & cut.output
    doAssert entries(runDir) == before,
      "a cut stream left output or temporary files behind"

  writeFile(runDir / "existing", "keep")
  createDir(runDir / "taken")
  checkRefusals(pack, runDir, "source text")
  checkRefusals(unpack, runDir, "stored.gz")

  when defined(posix):
    block targetThroughSymlink:
      createDir(runDir / "tree/nested")
      createDir(runDir / "tree/out")
      createSymlink(runDir / "tree/nested", runDir / "link")
      let encoded = run(pack, runDir, "source text", "link/../out/packed.gz")
      doAssert encoded.exitCode == 0,
        "pack chose the wrong target directory\n" & encoded.output
      let decoded =
        run(unpack, runDir, "tree/out/packed.gz", "link/../out/restored.txt")
      doAssert decoded.exitCode == 0,
        "unpack chose the wrong target directory\n" & decoded.output
      doAssert readFile(runDir / "tree/out/restored.txt") ==
        readFile(runDir / "source text")
      doAssert entries(runDir / "tree/out") == ["packed.gz", "restored.txt"].toHashSet

main()
