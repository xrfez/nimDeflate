"""Generate the corpus and time batches of Python's standard zlib."""
import random
import struct
import sys
import time
import zlib
from pathlib import Path

def corpus(name):
    rng = random.Random(7)
    if name in ("text", "text64", "tiny"):
        words = (
            "the sky grew dark as we walked along a narrow road through the quiet valley "
            "under tall trees and past the river where an old bridge stood at the edge of town "
            "some people had gathered near a house to hear stories about days long gone "
            "children ran down toward the water while others waited by a garden wall "
            "morning light touched the hills before clouds moved over the fields again "
            "she found a letter beside the door and read it slowly in a clear voice "
            "no one knew whether the wind would rise or fall before night came they carried "
            "their books home across the square after the last bell rang"
        ).encode().split()
        size = 65536 if name == "text64" else 2 << 20
        text = b"\n".join(
            b" ".join(rng.choices(words, k=rng.randint(6, 24))).capitalize() + b"."
            for _ in range(size // 40)
        )[:size]
        if name == "tiny":
            return [text[start:start + 128] for start in rng.choices(range(size - 127), k=20000)]
        return [text]
    if name == "floats":
        values = [100.0 * i for i in range(8)]
        data = bytearray()
        for _ in range(1 << 17):
            values = [value + rng.gauss(0, 1) for value in values]
            data.extend(struct.pack("<8f", *values))
        return [bytes(data)]
    return [rng.randbytes(1 << 20) if name == "noise" else bytes(4 << 20)]

def save(path, records):
    with path.open("wb") as out:
        for record in records:
            out.write(str(len(record)).encode() + b"\n" + record)

def compress(record, level, wbits):
    if wbits == 15:
        return zlib.compress(record, level)
    # zlib.compress takes wbits only from Python 3.11.
    packer = zlib.compressobj(level, zlib.DEFLATED, wbits)
    return packer.compress(record) + packer.flush()

def outputs(level, wbits, raw, packed, size):
    """What a row's run produces: the records decoded at level 0, else compressed."""
    if level:
        return [compress(record, level, wbits) for record in raw]
    return [zlib.decompress(record, wbits, size) for record in packed]

raw = corpus(sys.argv[1])
directory = Path(sys.argv[2])
encoded = {wbits: [compress(record, 6, wbits) for record in raw] for wbits in (15, 31)}
size = len(raw[0])
save(directory / "raw", raw)
save(directory / "zlib", encoded[15])
save(directory / "gzip", encoded[31])
print(sys.version.split()[0], zlib.ZLIB_RUNTIME_VERSION, flush=True)
for line in sys.stdin:
    words = line.split()
    level, wbits = int(words[-2]), int(words[-1])
    if words[0] == "check":
        save(directory / "python-out", outputs(level, wbits, raw, encoded[wbits], size))
        print("saved", flush=True)
        continue
    records = raw if level else encoded[wbits]
    start = time.perf_counter_ns()
    if level and wbits == 15:
        total = sum(len(zlib.compress(record, level)) for record in records)
    elif level:
        total = sum(len(compress(record, level, wbits)) for record in records)
    else:
        total = sum(len(zlib.decompress(record, wbits, size)) for record in records)
    end = time.perf_counter_ns()
    sum(len(r) for r in records)
    print(end - start, total, time.perf_counter_ns() - end, flush=True)
