"""Deterministic generated inputs for the compression-size benchmark."""

import base64
import struct
from functools import partial
from math import isqrt
from random import Random

WORDS = (
    "the of map tile layer record value station river height count north grid "
    "sample error status total index field name line point data open close water road place time"
).split()


class CorpusRandom:
    """Use only Random.random(), whose sequence with an integer seed is stable."""

    def __init__(self, seed):
        self.random = Random(seed).random

    def below(self, stop):
        return int(self.random() * stop)

    def choice(self, items):
        return items[self.below(len(items))]

    def bytes(self, size):
        data = bytearray()
        for _ in range((size + 5) // 6):
            data += self.below(1 << 48).to_bytes(6, "little")
        return bytes(data[:size])

    def jitter(self, scale):
        # Four uniform draws give a bell-shaped distribution without platform libm.
        bits = self.below(1 << 48)
        total = sum((bits >> shift) & 4095 for shift in (0, 12, 24, 36))
        return (total - 8190) * scale // 2365


def surface(rng, width, height, amplitude, noise):
    step = 32
    grid = [
        [rng.below(amplitude) for _ in range(width // step + 2)]
        for _ in range(height // step + 2)
    ]
    for y in range(height):
        gy, fy = divmod(y, step)
        row = [
            top * (step - fy) + bottom * fy
            for top, bottom in zip(grid[gy], grid[gy + 1])
        ]
        for x in range(width):
            gx, fx = divmod(x, step)
            value = (row[gx] * (step - fx) + row[gx + 1] * fx) // (step * step)
            yield value + rng.jitter(noise)


def terrain(rng, noise):
    return b"".join(struct.pack("<H", 1000 + v) for v in surface(rng, 256, 256, 3000, noise))


def gray(rng, noise, width=500, height=500):
    return bytes(max(0, min(255, v + 20)) for v in surface(rng, width, height, 200, noise))


def rgba(rng, noise):
    channels = [gray(rng, noise, 300, 220) for _ in range(3)]
    data = bytearray(b"\xff") * (300 * 220 * 4)
    for index, channel in enumerate(channels):
        data[index::4] = channel
    return bytes(data)


def triangle_wave(phase, period, amplitude):
    return (period // 2 - 2 * abs(phase % period - period // 2)) * amplitude // (period // 2)


def audio(rng):
    data = bytearray()
    for i in range(72_000):
        sample = triangle_wave(i, 203, 8000) + triangle_wave(i, 89, 4000)
        data += struct.pack("<hh", sample + rng.jitter(300), sample * 7 // 10 + rng.jitter(300))
    return bytes(data)


def drawing(rng):
    width = height = 500
    data = bytearray(b"\xf0\xf0\xf0\xff") * (width * height)
    for _ in range(60):
        color = rng.bytes(3) + b"\xff"
        x, y = rng.below(width - 20), rng.below(height - 20)
        strip = color * min(width - x, 10 + rng.below(190))
        for row in range(y, min(height, y + 5 + rng.below(75))):
            start = 4 * (row * width + x)
            data[start:start + len(strip)] = strip
    return bytes(data)


def mask(rng):
    return bytes(max(0, min(3, v // 100)) * 85 for v in surface(rng, 600, 500, 400, 3))


def text(rng):
    letters = "etaoinshrdlucmfwypvbgkjqxz"
    weighted = "".join(letter * weight for weight, letter in enumerate(reversed(letters), 1))
    words = [
        "".join(rng.choice(weighted) for _ in range(2 + rng.below(8)))
        for _ in range(3000)
    ]
    lines = []
    for _ in range(8000):
        line = [
            words[rng.below(1 << rng.below(12)) % len(words)]
            for _ in range(6 + rng.below(13))
        ]
        lines.append(" ".join(line).capitalize() + ".")
    return "\n".join(lines).encode("ascii")


def decimal(value, places):
    scale = 10 ** places
    whole, fraction = divmod(abs(value), scale)
    return f"{'-' if value < 0 else ''}{whole}.{fraction:0{places}d}"


def json_records(rng):
    records = []
    for i in range(5200):
        name = f"{rng.choice(WORDS)} {rng.choice(WORDS)}"
        lat = decimal(rng.below(18_000_000) - 9_000_000, 5)
        lon = decimal(rng.below(36_000_000) - 18_000_000, 5)
        tags = f'"{rng.choice(WORDS)}", "{rng.choice(WORDS)}"'
        ok = rng.choice(("true", "false"))
        records.append(
            f'{{"id": {i}, "name": "{name}", "lat": {lat}, "lon": {lon}, '
            f'"tags": [{tags}], "ok": {ok}, "score": {rng.below(10_000)}}}'
        )
    return ("[\n" + ",\n".join(records) + "\n]").encode("ascii")


def xml(rng):
    records = ["<list>\n"]
    for i in range(5000):
        records.append(
            f'  <item number="{i}">\n'
            f'    <description lang="en">{rng.choice(WORDS)}</description>\n'
            f'    <quantity unit="pieces">{rng.below(100)}</quantity>\n'
            f'    <location>building {rng.below(9)}</location>\n'
            '  </item>\n'
        )
    records.append("</list>\n")
    return "".join(records).encode("ascii")


def log_lines(rng):
    stamp = 0
    lines = []
    for _ in range(8000):
        stamp += rng.below(5)
        minute, second = divmod(stamp, 60)
        hour, minute = divmod(minute, 60)
        millis = rng.below(1000)
        severity = rng.choice(("INFO", "INFO", "INFO", "WARN", "DEBUG"))
        worker = rng.below(8)
        resource = f"/{rng.choice(WORDS)}/{rng.choice(WORDS)}"
        elapsed = rng.below(500)
        status = rng.choice((200, 200, 200, 404, 500))
        lines.append(
            f"2026-12-24 {hour:02d}:{minute:02d}:{second:02d}.{millis:03d} "
            f"[{severity}] server.worker-{worker}: request {resource} took {elapsed} ms "
            f"status={status}\n"
        )
    return "".join(lines).encode("ascii")


def csv(rng):
    lines = [
        ",".join(decimal(50_000 + rng.jitter(20_000), 3) for _ in range(8))
        for _ in range(9000)
    ]
    return ("\n".join(lines) + "\n").encode("ascii")


def integers(rng):
    return " ".join(str(rng.below(100_000)) for _ in range(90_000)).encode("ascii")


def alphabet_noise(rng, alphabet, size):
    return bytes(rng.choice(alphabet) for _ in range(size))


def repeated_dna(rng):
    alphabet = b"ACGT"
    source = alphabet_noise(rng, alphabet, 20_000)
    data = bytearray()
    while len(data) < 500_000:
        start = rng.below(18_000)
        segment = bytearray(source[start:start + 200 + rng.below(1800)])
        for _ in range(len(segment) // 50):
            segment[rng.below(len(segment))] = rng.choice(alphabet)
        data += segment
    return b">sample\n" + b"\n".join(data[i:i + 70] for i in range(0, 500_000, 70))


def records32(rng):
    data = bytearray()
    for i in range(12_000):
        data += struct.pack(
            "<IIHHIQd", i, rng.below(1000), rng.below(8), rng.below(300),
            1_700_000_000 + i * 7 + rng.below(5), rng.below(1 << 20), rng.below(1000) / 4,
        )
    return bytes(data)


def records24(rng):
    data = bytearray()
    x = y = 0
    for i in range(14_000):
        x += rng.jitter(100)
        y += rng.jitter(100)
        data += struct.pack("<IfffII", i, x / 100, y / 100, i / 10, rng.below(16), 7)
    return bytes(data)


def stl(rng):
    side = 64
    data = bytearray(80)
    data += struct.pack("<I", 2 * side * side)
    heights = list(surface(rng, side + 1, side + 1, 512, 0))
    for y in range(side):
        for x in range(side):
            corners = [(x, y), (x + 1, y), (x + 1, y + 1), (x, y + 1)]
            a, b, c, d = [(u * 32, v * 32, heights[v * (side + 1) + u]) for u, v in corners]
            for first, second, third in ((a, b, c), (a, c, d)):
                u = [p - q for p, q in zip(second, first)]
                v = [p - q for p, q in zip(third, first)]
                normal = [u[i - 2] * v[i - 1] - u[i - 1] * v[i - 2] for i in range(3)]
                length = isqrt(sum(n * n for n in normal) << 32)
                data += struct.pack(
                    "<12fH", *(n * 65536 / length for n in normal),
                    *(p / 64 for point in (first, second, third) for p in point), 0,
                )
    return bytes(data)


def pdf(rng):
    x = y = 30_000
    operators = []
    for i in range(22_000):
        x += rng.jitter(500)
        y += rng.jitter(500)
        command = "m" if i % 20 == 0 else "l"
        operators.append(f"{decimal(x, 2)} {decimal(y, 2)} {command}\n")
        if i % 20 == 19:
            operators.append("S\n")
    return "".join(operators).encode("ascii")


def indices(rng):
    data = bytearray()
    width = 201
    for y in range(120):
        for x in range(width - 1):
            a = y * width + x
            b, c, d = a + 1, a + width, a + width + 1
            triangles = (a, b, c, b, d, c) if rng.below(2) else (a, b, d, a, d, c)
            data += struct.pack("<6i", *triangles)
    return bytes(data)


def float32_columns(rng):
    data = bytearray()
    unit = 1 << 24
    values = [100 * unit] * 8
    for _ in range(48_000):
        values = [value + rng.jitter(unit) for value in values]
        data += struct.pack("<8f", *(value / unit for value in values))
    return bytes(data)


def float64_table(rng):
    data = bytearray()
    values = [400] * 4
    for i in range(10_000):
        values = [value + rng.choice((-1, 0, 0, 1, 2, -2)) for value in values]
        data += struct.pack("<5d", i / 10, *(value / 4 for value in values))
    return bytes(data)


KINDS = {
    "text": text,
    "float32 columns": float32_columns,
    "float64 table": float64_table,
    "noise": lambda rng: rng.bytes(400_000),
    "zeros": lambda rng: bytes(4 << 20),
    "terrain fine": partial(terrain, noise=3),
    "terrain rough": partial(terrain, noise=30),
    "audio stereo": audio,
    "RGBA fine": partial(rgba, noise=1),
    "RGBA rough": partial(rgba, noise=4),
    "gray8 fine": partial(gray, noise=2),
    "gray8 rough": partial(gray, noise=8),
    "flat drawing": drawing,
    "mask 4 values": mask,
    "JSON": json_records,
    "XML": xml,
    "log lines": log_lines,
    "CSV": csv,
    "integers as text": integers,
    "base64": lambda rng: base64.b64encode(rng.bytes(405_000)),
    "hex": lambda rng: rng.bytes(200_000).hex().encode("ascii"),
    "DNA random": partial(alphabet_noise, alphabet=b"ACGT", size=500_000),
    "DNA repeats": repeated_dna,
    "2-letter noise": partial(alphabet_noise, alphabet=b"ab", size=300_000),
    "records 32B": records32,
    "records 24B": records24,
    "STL triangles": stl,
    "PDF operators": pdf,
    "int32 indices": indices,
}
