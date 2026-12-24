## The Adler-32 accumulation kernel must use packed additions on both x86-64 targets.
## Not on Windows: this check disassembles Linux x86-64 binaries with nm and objdump.
## With 16 lanes, the probe's lane-count assertion failed. With bounds and overflow
## checks enabled, GCC's x86-64 kernel failed with "no paddd on %xmm" and Clang's
## kernel failed with "calls raiseIndexError" even though it had packed additions.
## Prints a SKIP line on other targets or when nm or objdump is missing from PATH.
## A build or disassembly command that exits with an error fails the test.

when defined(linux) and defined(amd64):
  import std/[os, osproc, strutils, tempfiles]

  proc checkedOutput(args: openArray[string]): string =
    let (output, code) = execCmdEx(quoteShellCommand(args))
    doAssert code == 0, quoteShellCommand(args) & "\n" & output
    result = output

  proc checkKernel(dir, source, target, mnemonic, register: string) =
    let binary = dir / target
    var args = @[
      getCurrentCompilerExe(),
      "c",
      "-d:release",
      "--hints:off",
      "--warnings:off",
      "--path:" & currentSourcePath().parentDir.parentDir / "src",
      "--nimcache:" & binary & "-cache",
      "-o:" & binary,
    ]
    # Inspect release code from the selected C compiler. Sanitizer instrumentation
    # blocks vectorization. The checksum tests exercise the instrumented code.
    for flag in parseCmdLine(getEnv("NIM_TEST_FLAGS")):
      let option = flag.split({':', '='}, maxsplit = 1)[0]
      if option in
          ["--cc", "--clang.exe", "--clang.linkerexe", "--gcc.exe", "--gcc.linkerexe"]:
        args.add flag
    args.add "--passC:-march=" & target
    args.add source
    discard checkedOutput(args)

    let symbols = checkedOutput(["nm", "--defined-only", binary])
    var kernel = ""
    for line in symbols.splitLines:
      let fields = line.splitWhitespace()
      if fields.len == 3 and fields[2].startsWith("batchSums_"):
        kernel = fields[2]
        break
    doAssert kernel.len > 0, "Adler-32 accumulation kernel missing in " & target

    let code = checkedOutput(
      ["objdump", "-d", "--no-show-raw-insn", "--disassemble=" & kernel, binary]
    )
    var packed = false
    for line in code.splitLines:
      let fields = line.splitWhitespace()
      if fields.len >= 3:
        doAssert not (fields[1].startsWith("call") and "raiseIndexError" in line),
          "Adler-32 accumulation kernel calls raiseIndexError in " & target & ": " &
            line.strip()
        if fields[1] == mnemonic and register in line:
          packed = true
    doAssert packed,
      "Adler-32 accumulation kernel has no " & mnemonic & " on " & register & " in " &
        target

  proc main() =
    let dir = createTempDir("adler-vector-", "")
    defer:
      removeDir(dir)
    let source = dir / "probe.nim"
    writeFile(
      source,
      "import nimDeflate/adler32 {.all.}\n" &
        "static: doAssert Lanes == 32, \"Adler-32 accumulation kernel needs 32 lanes\"\n" &
        "echo adler32(default(array[8192, byte]))\n",
    )
    checkKernel(dir, source, "x86-64", "paddd", "%xmm")
    checkKernel(dir, source, "x86-64-v3", "vpaddd", "%ymm")

  when isMainModule:
    if findExe("nm").len == 0 or findExe("objdump").len == 0:
      echo "SKIP tvector: nm or objdump is missing from PATH"
    else:
      main()
elif isMainModule:
  echo "SKIP tvector: disassembly requires Linux on amd64"
