"""Binary batch protocol. Each blob starts with its uint32 little-endian length.

For each flag byte until EOF:
  0 or 1: a damage flag and an input blob. Return 700 compressed blobs
  (level 0..9, strategy, window bits 9..15, wrapped then raw), then 10 flag
  bytes (byte 1 of zlib.compress at each level), then a reply for each of the
  60 Nim streams that follow the input (levels 0..9, wrapped then raw, return
  value then byte and string appends). A reply is bytes used (uint32 LE, zero
  on rejection) and an output blob. When the flag is 1, also return ten
  damaged blobs per writer (Nim then zlib) after each triple, each with its
  decode reply. A zlib reply rejects bytes after the stream; a raw reply
  ignores them and reports where they start.
  2: a form byte (0 raw, 1 zlib) and one stream, judged the same way.
  3: an input blob. Return zlib's wrapped and raw compressions of it, each with
  a trailing byte, then the reply for that stream.
"""

import random
import struct
import sys
import zlib

if sys.version_info < (3, 8):
    sys.exit("Python 3.8 or newer is needed")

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
        # Nothing may follow a zlib stream. Raw deflate ignores the rest.
        reply(out, changed, window, exact=window > 0)


def read_blob(src):
    size, = struct.unpack("<I", src.read(4))
    return src.read(size)


def check(src, out, mutate, rng):
    data = read_blob(src)
    compress(out, data)
    out.write(bytes(zlib.compress(data, level)[1] for level in range(10)))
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


def judge(src, out):
    form = src.read(1)
    window = 15 if form == b"\x01" else -15
    reply(out, read_blob(src), window, exact=window > 0)


def zlib_trailing(src, out):
    data = read_blob(src)
    for window in (15, -15):
        encoder = zlib.compressobj(6, wbits=window)
        stream = encoder.compress(data) + encoder.flush() + b"Z"
        write_blob(out, stream)
        reply(out, stream, window, exact=window > 0)


# A complete zlib member alone cannot prove the writer stopped there.
assert decode(zlib.compress(b"") + b"x", 15, True)[0] == 0, "accepted trailing byte"
raw = zlib.compressobj(wbits=-15)
raw_stream = raw.compress(b"") + raw.flush()
raw_used, raw_data = decode(raw_stream + b"x", -15, False)
assert raw_used == len(raw_stream) and raw_data == b"", "raw trailing not located"

with open(sys.argv[1], "rb") as requests, open(sys.argv[2], "wb") as answers:
    rng = random.Random(8128)
    while True:
        flag = requests.read(1)
        if not flag:
            break
        if flag == b"\x02":
            judge(requests, answers)
        elif flag == b"\x03":
            zlib_trailing(requests, answers)
        else:
            check(requests, answers, flag == b"\x01", rng)
