#!/usr/bin/env python3
"""Developer only: turn the exact reviewed private UFP1 journal into UFR1.

Never commit or upload the input journal. Output excludes all original edit bytes.
"""
import argparse
import gzip
import hashlib
import struct
from pathlib import Path

RAW_SHA = "a0ee6bcf9b1749f75ed7a10f7cb94e7479b1e14bf480dde9747c051ee9767271"
RECIPE_SHA = "a85db452eaf04da0211571adcc546d448b807a11772229dab42a041a7829d7e8"

def sha(data):
    return hashlib.sha256(data).hexdigest()

def recipe_from_journal(path):
    if path.stat().st_size > 1048576:
        raise ValueError("oversized journal")
    with gzip.open(path, "rb") as f:
        raw = f.read(1048577)
    if sha(raw) != RAW_SHA or raw[:4] != b"UFP1":
        raise ValueError("not the reviewed private journal")
    out = bytearray(b"UFR1" + raw[4:80])
    pos = 80
    for _ in range(struct.unpack_from("<I", raw, 76)[0]):
        _, before, after = struct.unpack_from("<III", raw, pos)
        out += raw[pos:pos+12]
        pos += 12
        out += raw[pos+before:pos+before+after]
        pos += before+after
    if pos != len(raw) or sha(out) != RECIPE_SHA:
        raise ValueError("recipe content mismatch")
    return out

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("private_journal", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    recipe = recipe_from_journal(args.private_journal)
    with args.output.open("xb") as f:
        f.write(recipe)
    print("Verified forward recipe SHA256:", sha(recipe))
