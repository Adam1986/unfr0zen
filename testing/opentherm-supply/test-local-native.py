#!/usr/bin/env python3
"""CI tests require only open-source objects, never private firmware."""
import sys
from pathlib import Path
from local_native import verify_objects, build, journal, require, PROFILE, link, sha

normal, managed = (Path(p).read_bytes() for p in sys.argv[1:3])
verify_objects(normal, managed)
for obj in (normal, managed):
    bad = bytearray(obj)
    bad[-1] ^= 1
    try:
        verify_objects(bad, managed) if obj == normal else verify_objects(normal,bad)
    except ValueError:
        pass
    else:
        raise AssertionError("modified object accepted")
try:
    build(b"not stock", managed)
except ValueError:
    pass
else:
    raise AssertionError("unknown stock accepted")
# Optional local fixture; never supply this file in CI or add it to git.
if len(sys.argv) == 4:
    stock = Path(sys.argv[3]).read_bytes()
    assert sha(build(stock, normal, False)) == PROFILE["installed"]
    output = build(stock, managed)
    assert sha(output) == PROFILE["managed"]
    assert sha(journal(stock, output)) == PROFILE["raw_journal"]
print("Native object gates passed.")
