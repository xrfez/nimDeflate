"""Binary batch protocol. Each blob starts with its uint32 little-endian length.

For each flag byte (1 for damage, 0 otherwise) and input blob until EOF,
return 700 compressed blobs in order of level (0..9), strategy (below), window bits (9..15),
then wrapped before raw.
Each input is followed by 60 Nim streams (levels 0..9, wrapped then raw,
return value then byte and string appends). Reply to each with bytes used
(uint32 LE, zero on rejection) and an output blob. For the five short inputs
marked by a leading flag byte before the input blob, also return ten damaged
blobs per writer (Nim then zlib) after each triple, each with its decode reply.
"""

import random
import struct
import sys
import zlib

STRATEGIES = (zlib.Z_DEFAULT_STRATEGY, zlib.Z_FILTERED, zlib.Z_HUFFMAN_ONLY,
              zlib.Z_RLE, zlib.Z_FIXED)


def write_blob(out, data):
    out.write(struct.pack("<I", len(data)))
    out.write(data)


def compress(out, data):
    for level in range(10):
        for strategy in STRATEGIES:
            for bits in range(9, 16):
                for window in (bits, -bits):
                    encoder = zlib.compressobj(level, wbits=window, strategy=strategy)
                    write_blob(out, encoder.compress(data) + encoder.flush())


def decode(stream, window, exact):
    decoder = zlib.decompressobj(window)
    try:
        data = decoder.decompress(stream)
    except zlib.error:
        data = b""
    used = len(stream) - len(decoder.unused_data) if decoder.eof else 0
    if exact and decoder.unused_data:
        used = 0
    return used, data


def reply(out, stream, window, *, exact=True):
    used, data = decode(stream, window, exact)
    out.write(struct.pack("<I", used))
    write_blob(out, data)


def damage(out, stream, window, rng):
    for i in range(10):
        if i < 3:
            changed = stream[:rng.randrange(len(stream))]
        else:
            changed = bytearray(stream)
            changed[rng.randrange(len(stream))] ^= rng.randrange(1, 256)
        write_blob(out, changed)
        reply(out, changed, window, exact=False)


def read_blob(src):
    size, = struct.unpack("<I", src.read(4))
    return src.read(size)


def check(src, out, mutate, rng):
    data = read_blob(src)
    compress(out, data)
    for level in range(10):
        for window in (15, -15):
            stream = read_blob(src)
            reply(out, stream, window)
            reply(out, read_blob(src), window)
            reply(out, read_blob(src), window)
            if mutate:
                encoder = zlib.compressobj(level, wbits=window)
                damage(out, stream, window, rng)
                damage(out, encoder.compress(data) + encoder.flush(), window, rng)


# A complete first member alone cannot prove the writer stopped there.
assert decode(zlib.compress(b"") + b"x", 15, True)[0] == 0, "accepted trailing byte"

with open(sys.argv[1], "rb") as requests, open(sys.argv[2], "wb") as answers:
    rng = random.Random(8128)
    while flag := requests.read(1):
        check(requests, answers, flag == b"\x01", rng)
