#!/usr/bin/env python3
"""Writes tests/Fixtures/zstd-models/<name>.rbxm: Studio's own binary fixtures with every chunk
re-compressed as a Zstandard frame by libzstd (python-zstandard; `pip install zstandard`).

Studio-published places use Zstandard chunks, but the fixtures in tests/Fixtures/models are LZ4,
so these are the same models in the other compression. Specs/Zstd.spec checks that each one loads
to exactly what the LZ4 original does.

    python3 tools/make-zstd-fixtures.py
"""
import os
import struct

import zstandard

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MODELS = os.path.join(ROOT, "tests", "Fixtures", "models")
OUT = os.path.join(ROOT, "tests", "Fixtures", "zstd-models")
# (model, zstd level, content checksum)
CASES = [
    ("three-nested-folders", 3, False),
    ("default-inserted-part", 19, True),
    ("sharedstring", 1, False),
    ("cframe-special-cases", 12, True),
    ("sequences", 22, False) if os.path.exists(os.path.join(MODELS, "sequences")) else ("three-uigradients", 22, False),
]


def lz4_block(src, size):
    out = bytearray()
    ip = 0
    while True:
        token = src[ip]; ip += 1
        lit = token >> 4
        if lit == 15:
            while True:
                b = src[ip]; ip += 1; lit += b
                if b != 255: break
        out += src[ip:ip + lit]; ip += lit
        if ip >= len(src): break
        off = src[ip] | (src[ip + 1] << 8); ip += 2
        ml = token & 15
        if ml == 15:
            while True:
                b = src[ip]; ip += 1; ml += b
                if b != 255: break
        ml += 4
        for _ in range(ml): out.append(out[-off])
    assert len(out) == size
    return bytes(out)


def convert(data, level, checksum):
    comp = zstandard.ZstdCompressor(level=level, write_content_size=True, write_checksum=checksum)
    out = bytearray(data[:32])
    pos = 32
    while pos < len(data):
        name = data[pos:pos + 4]
        clen, ulen = struct.unpack("<II", data[pos + 4:pos + 12])
        pos += 16
        payload = data[pos:pos + (clen or ulen)]
        pos += clen or ulen
        if clen:
            payload = lz4_block(payload, ulen)
        if name == b"END\0":
            out += name + struct.pack("<III", 0, ulen, 0) + payload
        else:
            frame = comp.compress(payload)
            out += name + struct.pack("<III", len(frame), ulen, 0) + frame
    return bytes(out)


os.makedirs(OUT, exist_ok=True)
for name, level, checksum in CASES:
    src = os.path.join(MODELS, name, "binary.rbxm")
    if not os.path.exists(src):
        continue
    data = convert(open(src, "rb").read(), level, checksum)
    open(os.path.join(OUT, name + ".rbxm"), "wb").write(data)
    print("%-26s zstd level %2d checksum=%-5s %6d bytes" % (name, level, checksum, len(data)))
