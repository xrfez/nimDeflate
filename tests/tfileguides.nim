## Run the large-file programs from their Markdown pages.
## The old programs created samples without arguments. Removing the usage check
## failed without arguments, and one name exited 0. Skipping either output name lost
## its refusal, sending final on the first read cut the input, ignoring the decoder
## status published a cut stream, and removing cleanup left temporary output behind,
## also for an empty target, where `.part` is written and the move fails.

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
  let (one, oneCode) = run(program, dir, "one")
  doAssert oneCode == 1 and one.startsWith("Usage: " & name & " "),
    name & " did not exit 1 with one name\n" & one
  let (three, threeCode) = run(program, dir, "a", "b", "c")
  doAssert threeCode == 1 and three.startsWith("Usage: " & name & " "),
    name & " did not exit 1 with three names\n" & three

proc checkRefusals(program, dir, source: string) =
  let original = readFile(dir / source)
  let before = entries(dir)
  for (target, occupied) in [
    ("existing", "existing"),
    ("taken", "taken"),
    ("partial", "partial.part"),
    ("partial-dir", "partial-dir.part"),
    (source, source),
  ]:
    let (output, code) = run(program, dir, source, target)
    doAssert code != 0 and ("output already exists: " & occupied) in output,
      program.splitFile.name & " did not refuse existing path " & occupied & "\n" &
        output
  block emptyTarget:
    let (output, code) = run(program, dir, source, "")
    doAssert code != 0 and entries(dir) == before,
      program.splitFile.name & " left files behind for an empty target\n" & output
  let (output, code) = run(program, dir, source, "missing" / "output")
  doAssert code != 0 and "missing" in output,
    "expected a target creation error\n" & output
  doAssert readFile(dir / source) == original, "source changed"
  doAssert readFile(dir / "existing") == "keep", "existing target changed"
  doAssert dirExists(dir / "taken"), "existing directory changed"
  doAssert readFile(dir / "partial.part") == "keep part", "existing .part file changed"
  doAssert dirExists(dir / "partial-dir.part"), "existing .part directory changed"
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
  writeFile(runDir / "partial.part", "keep part")
  createDir(runDir / "partial-dir.part")
  checkRefusals(pack, runDir, "source text")
  checkRefusals(unpack, runDir, "stored.gz")

main()
