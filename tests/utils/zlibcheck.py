"""Nim sends a damage flag, an input blob and 120 streams per sample. A blob
is a little-endian uint32 length followed by that many bytes.

Return 750 streams (levels 0..9, five strategies, window bits 9..15,
wrapped then raw, then one gzip stream with window 31). Then decode the Nim
streams in order (levels 0..9, zlib then raw then gzip, return value, then byte
and string appends, then the one written in pieces). Each stream goes back as a
blob with its reply after it: the bytes used (little-endian uint32, zero on
rejection) and an output blob; for a rejected stream the blob is what zlib gave
before it stopped. With the flag set, follow each four replies with ten damaged
streams from each writer (Nim then zlib), sent the same way.
Then, with the flag set, decode streams with flushes in them (four levels, zlib then
raw then gzip): a uint32 count of parts, then what the writer gave up to each flush and
to the end. For each part send what zlib can decode as soon as it has it, and after the
last one a uint32 that is 1 if the stream ended exactly there.
Print the version of the zlib that ran.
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


def decode_prefix(stream, window):
    """What zlib gives before it raises. The raising call's output is lost, so
    the stream is fed one byte at a time."""
    decoder = zlib.decompressobj(window)
    data = bytearray()
    try:
        for start in range(len(stream)):
            data += decoder.decompress(stream[start:start + 1])
    except zlib.error:
        pass
    return bytes(data)


def decode(stream, window, exact):
    decoder = zlib.decompressobj(window)
    try:
        data = decoder.decompress(stream)
    except zlib.error:
        return 0, decode_prefix(stream, window)
    used = len(stream) - len(decoder.unused_data) if decoder.eof else 0
    if exact and decoder.unused_data:
        used = 0
    return used, data


def reply(out, stream, window, *, exact=True):
    used, data = decode(stream, window, exact)
    write_blob(out, stream)
    out.write(struct.pack("<I", used))
    write_blob(out, data)


def damage(out, stream, window, rng):
    def send(changed):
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


def check_flushed(src, out):
    for _ in range(4):
        for window in (15, -15, 31):
            decoder = zlib.decompressobj(window)
            count, = struct.unpack("<I", src.read(4))
            for _ in range(count):
                write_blob(out, decoder.decompress(read_blob(src)))
            out.write(struct.pack("<I", decoder.eof and not decoder.unused_data))


def check(src, out, mutate, rng, gzip_rng):
    data = read_blob(src)
    compress(out, data)
    for level in range(10):
        for window in (15, -15, 31):
            stream = read_blob(src)
            reply(out, stream, window)
            for _ in range(3):
                reply(out, read_blob(src), window)
            if mutate:
                encoder = zlib.compressobj(level, wbits=window)
                # Its own generator keeps gzip from moving the other formats' damage.
                chosen = gzip_rng if window == 31 else rng
                damage(out, stream, window, chosen)
                damage(out, encoder.compress(data) + encoder.flush(), window, chosen)
    if mutate:
        check_flushed(src, out)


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

print(zlib.ZLIB_RUNTIME_VERSION)
