## Bounds on deterministic 150,000-byte inputs at levels 1, 6, and 9.
## Removing reach, fixing it at 4096, and cutting blocks at 65535 bytes
## each exceeded at least one bound.

import std/assertions
import nimDeflate

const DataSize = 150_000

type
  Generator = object
    state: uint32

  Kind = enum
    jsonRecords
    base64Text
    noisyGray
    flatUi
    fasta

proc pick(g: var Generator, limit: int): int =
  g.state = g.state xor (g.state shl 13)
  g.state = g.state xor (g.state shr 17)
  g.state = g.state xor (g.state shl 5)
  result = int(g.state mod limit.uint32)

proc json(g: var Generator): string =
  const Words = ["lake", "station", "river", "bridge", "park", "road", "field", "town"]
  result = "[\n"
  var id = 0
  while result.len < DataSize:
    result.add "{\"id\": " & $id & ", \"name\": \"" & Words[g.pick(Words.len)] & " " &
      Words[g.pick(Words.len)] & "\", \"latE5\": " & $(g.pick(18_000_001) - 9_000_000) &
      ", \"lonE5\": " & $(g.pick(36_000_001) - 18_000_000) & ", \"tag\": \"" &
      Words[g.pick(Words.len)] & "\", \"ok\": " & $(g.pick(2) == 0) & ", \"score\": " &
      $g.pick(10000) & "},\n"
    inc id
  # Fill with JSON whitespace when another whole record won't fit.
  result.setLen(DataSize - 1)
  while result[^1] != '\n':
    result.setLen(result.len - 1)
  result[^2] = ' '
  while result.len < DataSize - 1:
    result.add ' '
  result.add ']'

proc base64(g: var Generator): string =
  const Alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
  result = newString(DataSize)
  for c in result.mitems:
    c = Alphabet[g.pick(Alphabet.len)]

proc gray(g: var Generator): string =
  const
    Width = 500
    Step = 32
    GridWidth = Width div Step + 2
    GridHeight = (DataSize div Width) div Step + 2
  var heights: array[GridHeight, array[GridWidth, int]]
  for row in heights.mitems:
    for height in row.mitems:
      height = 20 + g.pick(200)
  result = newString(DataSize)
  for y in 0 ..< DataSize div Width:
    let top = y div Step
    let fy = y mod Step
    for x in 0 ..< Width:
      let left = x div Step
      let fx = x mod Step
      let a = heights[top][left] * (Step - fx) + heights[top][left + 1] * fx
      let b = heights[top + 1][left] * (Step - fx) + heights[top + 1][left + 1] * fx
      let shade = (a * (Step - fy) + b * fy) div (Step * Step)
      let noise = g.pick(5) + g.pick(5) - 4
      result[y * Width + x] = char(clamp(shade + noise, 0, 255))

proc flat(g: var Generator): string =
  const
    Width = 250
    Height = DataSize div (4 * Width)
  result = newString(DataSize)
  for i in countup(0, result.high, 4):
    result[i] = '\xf0'
    result[i + 1] = '\xf0'
    result[i + 2] = '\xf0'
    result[i + 3] = '\xff'
  for _ in 0 ..< 45:
    let color = [char(g.pick(256)), char(g.pick(256)), char(g.pick(256)), '\xff']
    let x = g.pick(Width - 20)
    let y = g.pick(Height - 20)
    let w = 10 + g.pick(90)
    let h = 5 + g.pick(35)
    for row in y ..< min(Height, y + h):
      for col in x ..< min(Width, x + w):
        let pixel = (row * Width + col) * 4
        for n, channel in color:
          result[pixel + n] = channel

proc dna(g: var Generator): string =
  const Bases = "ACGT"
  var reference = newString(20_000)
  for c in reference.mitems:
    c = Bases[g.pick(Bases.len)]
  result = ">sample\n"
  while result.len < DataSize:
    let start = g.pick(18_000)
    let count = 200 + g.pick(1800)
    var fragment = reference[start ..< start + count]
    for _ in 0 ..< count div 50:
      fragment[g.pick(count)] = Bases[g.pick(Bases.len)]
    for base in fragment:
      result.add base
      if (result.len - 8) mod 71 == 70:
        result.add '\n'
  result.setLen(DataSize)

proc main*() =
  const
    Levels = [1, 6, 9]
    # Each limit is the measured byte count plus 0.3%, rounded down.
    Bounds: array[Kind, array[3, int]] = [
      [33884, 26737, 25175], # JSON
      [113649, 113649, 113649], # base64
      [114120, 112278, 112278], # noisy grayscale
      [3399, 1165, 1144], # flat UI
      [50980, 38542, 27524], # FASTA
    ]
  for kind in Kind:
    var g = Generator(state: 0x9E3779B9'u32)
    let data =
      case kind
      of jsonRecords:
        g.json()
      of base64Text:
        g.base64()
      of noisyGray:
        g.gray()
      of flatUi:
        g.flat()
      of fasta:
        g.dna()
    doAssert data.len == DataSize
    for i, level in Levels:
      let size = deflate(data.toOpenArrayByte(0, data.high), level).len
      let bound = Bounds[kind][i]
      doAssert size <= bound,
        $kind & " level " & $level & " produced " & $size & " bytes, limit " & $bound

when isMainModule:
  main()
