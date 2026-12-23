"""Binary batch protocol. Each blob starts with its uint32 little-endian length.

For each input blob until EOF, return 700 compressed blobs in order of level
(0..9), strategy (below), window bits (9..15), then wrapped before raw.
"""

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


with open(sys.argv[1], "rb") as requests, open(sys.argv[2], "wb") as answers:
    while header := requests.read(4):
        size, = struct.unpack("<I", header)
        compress(answers, requests.read(size))
