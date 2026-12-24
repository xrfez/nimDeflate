"""Nim sends a damage flag, an input blob and 90 streams per sample. A blob
is a little-endian uint32 length followed by that many bytes.

Return 750 streams (levels 0..9, five strategies, window bits 9..15,
wrapped then raw, then one gzip stream with window 31). Then decode the Nim
streams in order (levels 0..9, zlib then raw then gzip, return value then byte
and string appends). Each reply
gives the bytes used (little-endian uint32, zero on rejection) and an output
blob. With the flag set, follow each zlib or raw triple of replies with ten damaged
streams from each writer (Nim then zlib), each with its own reply.
End each mutated level with ten damaged gzip streams from zlib.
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
            for window in (9, -9, 10, -10, 11, -11, 12, -12, 13, -13, 14, -14, 15, -15, 31):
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
    def send(changed):
        write_blob(out, changed)
        # The appended nonzero byte is trailing for both wrappers.
        reply(out, changed, window, exact=window > 0)

    for _ in range(3):
        send(stream[:rng.randrange(len(stream))])
    send(stream + b"Z")
    changed = bytearray(stream)
    changed[-1] ^= 1
    send(changed)
    for _ in range(5):
        changed = bytearray(stream)
        changed[rng.randrange(len(stream))] ^= rng.randrange(1, 256)
        send(changed)


def read_blob(src):
    size, = struct.unpack("<I", src.read(4))
    return src.read(size)


def check(src, out, mutate, rng, gzip_rng):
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
        for _ in range(3):
            reply(out, read_blob(src), 31)
        if mutate:
            encoder = zlib.compressobj(level, wbits=31)
            damage(out, encoder.compress(data) + encoder.flush(), 31, gzip_rng)


# A complete zlib member alone cannot prove the writer stopped there.
assert decode(zlib.compress(b"") + b"x", 15, True)[0] == 0, "accepted trailing byte"
raw = zlib.compressobj(wbits=-15)
raw_stream = raw.compress(b"") + raw.flush()
raw_used, raw_data = decode(raw_stream + b"x", -15, False)
assert raw_used == len(raw_stream) and raw_data == b"", "raw trailing not located"

with open(sys.argv[1], "rb") as requests, open(sys.argv[2], "wb") as answers:
    rng = random.Random(8128)
    gzip_rng = random.Random(1952)
    while True:
        flag = requests.read(1)
        if not flag:
            break
        check(requests, answers, flag == b"\x01", rng, gzip_rng)
