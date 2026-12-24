## Bounds on the sizes of deterministic inputs at levels 1, 6, 7, and 9: five kinds
## of 150,000 bytes and two noisy images of 20,000.
## Removing the limit on three-byte matches at levels 4 to 9 exceeded the bounds
## of JSON and base64 at levels 6 and 9. Applying it at levels 1 to 3 too
## exceeded the bounds of all three noisy images at level 1. Cutting blocks at
## 65535 bytes exceeded the bounds of the flat UI at levels 6 and 9.

import std/assertions
import nimDeflate

const
  DataSize = 150_000
  SmallSize = 20_000

type
  Generator = object
    state: uint32

  Kind = enum
    jsonRecords
    base64Text
    noisyGray
    flatUi
    fasta
    smallRgb
    smallGray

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

proc shades(g: var Generator, width, height: int): seq[int] =
  # A coarse grid of random heights, blended in between.
  const Step = 32
  let gridWidth = width div Step + 2
  var heights = newSeq[int](gridWidth * (height div Step + 2))
  for value in heights.mitems:
    value = 20 + g.pick(200)
  result = newSeq[int](width * height)
  for y in 0 ..< height:
    let fy = y mod Step
    for x in 0 ..< width:
      let corner = y div Step * gridWidth + x div Step
      let fx = x mod Step
      let a = heights[corner] * (Step - fx) + heights[corner + 1] * fx
      let b =
        heights[corner + gridWidth] * (Step - fx) + heights[corner + gridWidth + 1] * fx
      result[y * width + x] = (a * (Step - fy) + b * fy) div (Step * Step)

proc image(g: var Generator, size, width, channels, noise: int): string =
  ## A smooth image of `channels` bytes a pixel. Each byte is off by less than
  ## `noise`, small errors being the most likely.
  let smooth = g.shades(width, size div (width * channels) + 1)
  result = newString(size)
  for i, c in result.mpairs:
    let error = g.pick(noise) + g.pick(noise) - noise + 1
    c = char(clamp(smooth[i div channels] + error, 0, 255))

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
  ## Checks compressed size bounds at levels 1, 6, 7, and 9 for JSON, base64,
  ## noisy grayscale, flat UI, FASTA, and small noisy RGB and grayscale images.
  const
    Levels = [1, 6, 7, 9]
    # Each limit is the measured byte count plus at most 0.3%.
    Bounds: array[Kind, array[4, int]] = [
      [34638, 27215, 26508, 25175], # JSON
      [116257, 113649, 113940, 113649], # base64
      [113847, 120360, 120360, 120360], # noisy grayscale
      [3399, 1165, 1146, 1144], # flat UI
      [50985, 38542, 32849, 27524], # FASTA
      [16674, 16924, 16924, 16924], # 20,000-byte RGB
      [17057, 17363, 17386, 17363], # 20,000-byte grayscale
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
        g.image(DataSize, width = 500, channels = 1, noise = 5)
      of flatUi:
        g.flat()
      of fasta:
        g.dna()
      of smallRgb:
        g.image(SmallSize, width = 80, channels = 3, noise = 8)
      of smallGray:
        g.image(SmallSize, width = 200, channels = 1, noise = 8)
    doAssert data.len == (if kind >= smallRgb: SmallSize else: DataSize)
    for i, level in Levels:
      let size = deflate(data.toOpenArrayByte(0, data.high), level).len
      let bound = Bounds[kind][i]
      doAssert size <= bound,
        $kind & " level " & $level & " produced " & $size & " bytes, limit " & $bound

when isMainModule:
  main()
