#!/usr/bin/env python3
"""Offline native patching and Linux SSH installer, using only Python stdlib.
No native code is executed on the host. The shared remote-deploy.sh implements
all thermostat-side checks, backup, installation, rollback and reboot.
"""
import argparse
import gzip
import hashlib
import io
import ipaddress
import os
from pathlib import Path
import re
import struct
import subprocess
import sys
import tarfile
import tempfile

DIR = Path(__file__).resolve().parent
STOCK = "d28f3e8ec232c4ef122f72ceb1028ddf480a0ad8454677bfc9e818a13cbb7c52"
INSTALLED = "d382a5571fa8d8e83016c7ee3ec7104560ffc4d63f57b041654d16ddfc5db12e"
MANAGED = "659aa48b5a4b1c2a2e0b40f2e4633301c1985282959fe91698ade254c0dc13a1"
RECIPE = "a85db452eaf04da0211571adcc546d448b807a11772229dab42a041a7829d7e8"
RAW = "a0ee6bcf9b1749f75ed7a10f7cb94e7479b1e14bf480dde9747c051ee9767271"
PUBLIC_R5 = "5d64c7e6b339cd6f623bb2c4e2292f371ebe87a03e0eeeeabb63b695b30f0926"
MAX_JOURNAL = 1048576
MAX_IMAGE = 33554432
MAX_ARCHIVE = MAX_IMAGE + MAX_JOURNAL + 32768

def sha(data):
    return hashlib.sha256(data).hexdigest()

def require(ok, message):
    if not ok:
        raise ValueError(message)

def limited(path, limit):
    require(path.is_file() and not path.is_symlink(), f"unsafe input: {path}")
    with path.open("rb") as f:
        data = f.read(limit + 1)
    require(len(data) <= limit, f"oversized input: {path}")
    return data

def decompress(data):
    require(len(data) <= MAX_JOURNAL, "compressed journal too large")
    with gzip.GzipFile(fileobj=io.BytesIO(data)) as f:
        raw = f.read(MAX_JOURNAL + 1)
    require(len(raw) <= MAX_JOURNAL, "expanded journal too large")
    return raw

def parse(raw, recipe=False, stock=None):
    require(80 <= len(raw) <= MAX_JOURNAL and raw[:4] == (b"UFR1" if recipe else b"UFP1"), "invalid journal magic/size")
    sl, ol = struct.unpack_from("<II", raw, 4)
    sh, oh = raw[12:44].hex(), raw[44:76].hex()
    count, = struct.unpack_from("<I", raw, 76)
    require(0 < sl <= ol <= MAX_IMAGE and 0 < count <= (len(raw)-80)//12, "invalid lengths/count")
    if recipe:
        require(stock is not None and len(stock) == sl and sha(stock) == sh, "recipe stock mismatch")
    pos, end = 80, 0
    edits = []
    for i in range(count):
        require(pos+12 <= len(raw), "truncated edit header")
        o, a, b = struct.unpack_from("<III", raw, pos)
        pos += 12
        require(end <= o and o+a <= sl and o+b <= ol, "overlap/out-of-bounds edit")
        if i == count-1:
            require(o == sl and a == 0 and b == ol-sl, "invalid final append")
        else:
            require(o < sl and a > 0 and a == b, "invalid in-place edit")
        if recipe:
            before = stock[o:o+a]
        else:
            require(pos+a <= len(raw), "truncated original bytes")
            before = raw[pos:pos+a]
            pos += a
        require(pos+b <= len(raw), "truncated replacement bytes")
        after = raw[pos:pos+b]
        pos += b
        edits.append((o, before, after))
        end = o+a
    require(pos == len(raw), "trailing journal data")
    return sl, ol, sh, oh, edits

def apply(source, journal, reverse=False):
    sl, ol, sh, oh, edits = journal
    size, dest, ih, dh = (ol, sl, oh, sh) if reverse else (sl, ol, sh, oh)
    require(len(source) == size and sha(source) == ih, "source checksum/size mismatch")
    out = bytearray(dest)
    out[:min(size,dest)] = source[:min(size,dest)]
    for o, before, after in edits:
        old, new = (after,before) if reverse else (before,after)
        require(source[o:o+len(old)] == old, "original edit bytes mismatch")
        out[o:o+len(new)] = new
    result = bytes(out)
    require(len(result) == dest and sha(result) == dh, "result checksum/size mismatch")
    return result

def materialize_recipe(stock, recipe):
    sl, ol, sh, oh, edits = parse(recipe, recipe=True, stock=stock)
    raw = bytearray(b"UFP1" + recipe[4:80])
    for offset, before, after in edits:
        raw += struct.pack("<III", offset, len(before), len(after)) + before + after
        require(len(raw) <= MAX_JOURNAL, "reconstructed journal too large")
    return bytes(raw)

def prepare(installed, original, recipe):
    require(sha(installed) == INSTALLED, "unsupported installed native image")
    require(sha(recipe) == RECIPE, "forward recipe checksum mismatch")
    original_j = parse(decompress(original))
    require(original_j[2:4] == (STOCK,INSTALLED), "incompatible original journal")
    stock = apply(installed, original_j, reverse=True)
    require(apply(stock, original_j) == installed, "original journal roundtrip failed")
    raw = materialize_recipe(stock, recipe)
    require(sha(raw) == RAW, "reconstructed journal content mismatch")
    managed = parse(raw)
    require(managed[2:4] == (STOCK, MANAGED), "incompatible managed journal")
    candidate = apply(stock, managed)
    require(apply(candidate, managed, reverse=True) == stock, "managed journal roundtrip failed")
    return candidate, gzip.compress(raw, mtime=0)

def native_archive(data):
    require(len(data) <= MAX_ARCHIVE, "native archive too large")
    expected = {"nestlabs/sbin/nlclient":MAX_IMAGE, "etc/unfr0zen/nlclient.undo.gz":MAX_JOURNAL}
    files = {}
    with tarfile.open(fileobj=io.BytesIO(data), mode="r:") as tar:
        for member in tar:
            require(member.name in expected and member.name not in files and member.isfile()
                    and 0 < member.size <= expected[member.name], "unexpected native archive entry")
            f = tar.extractfile(member)
            require(f is not None, "missing archive entry")
            files[member.name] = f.read()
            require(len(files[member.name]) == member.size, "truncated archive member")
    require(files.keys() == expected.keys(), "incomplete native archive")
    return files["nestlabs/sbin/nlclient"], files["etc/unfr0zen/nlclient.undo.gz"]

def preflight_command():
    return (
        'set -eu; n=/nestlabs/sbin/nlclient; j=/etc/unfr0zen/nlclient.undo.gz; '
        '[ "$(id -u)" = 0 ]; [ "$(uname -m)" = armv7l ]; '
        '[ -e /sys/bus/platform/devices/0.sensor-mcu-gpios/detect#/value ]; '
        'case "$(cat /etc/unfr0zen/version)" in "unfr0zen v0.6.1"|"unfr0zen 0.6.1"|v0.6.1|0.6.1) ;; *) echo "Official v0.6.1 required" >&2; exit 1;; esac; '
        'for f in "$n" "$j"; do [ -f "$f" ] && [ ! -L "$f" ] || exit 1; done; '
        f'[ "$(sha256sum "$n" | awk \'{{print $1}}\')" = {INSTALLED} ] || {{ echo "Unsupported native image" >&2; exit 1; }}; '
        'd=/media/scratch/.unfr0zen; h=$(sha256sum "$d/bin/nestlocal" | awk \'{print $1}\'); '
        'official=$(awk \'$2=="bin/nestlocal" {print $1}\' "$d/manifest"); '
        f'case "$h" in "$official"|{PUBLIC_R5}) ;; *) echo "Unsupported daemon baseline" >&2; exit 1;; esac; '
        'tar -cf - -C / nestlabs/sbin/nlclient etc/unfr0zen/nlclient.undo.gz'
    )

def ssh_args(host):
    return ["ssh", "-T", "-o", "ConnectTimeout=15", f"root@{host}"]

def wake():
    print("Wake the Nest by pressing its ring; enter the SSH password promptly.")
    input("Press Enter when awake: ")

def get_native(host):
    print("Read-only preflight")
    wake()
    with subprocess.Popen(ssh_args(host)+[preflight_command()], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE) as p:
        data = p.stdout.read(MAX_ARCHIVE+1)
        if len(data) > MAX_ARCHIVE:
            p.kill()
            raise ValueError("native transfer exceeds size limit")
        require(p.wait() == 0, "read-only preflight refused or interrupted")
    return native_archive(data)

def input_ip():
    while True:
        try:
            return str(ipaddress.IPv4Address(input("Nest IP address: ").strip()))
        except ipaddress.AddressValueError:
            print("Enter a valid IPv4 address.")

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("operation", choices=["install","rollback","verify"], nargs="?", default="install")
    operation = parser.parse_args().operation
    expected = original_hash = managed_hash = "0"*64
    archive = b""
    if operation == "install":
        print("Experimental maximum supply control: official v0.6.1 or reviewed public r5, exact 6.4-8 native image.")
        print("Disable supply-temperature automations. Have physical recovery access and independent heating.")
        if input("Type BACKUP to confirm a verified NAND backup of THIS thermostat: ") != "BACKUP":
            return 1
        daemon = limited(DIR/"nestlocal-armv7", MAX_IMAGE)
        parts = limited(DIR/"nestlocal-armv7.sha256",1024).decode().split()
        require(len(parts)==2 and parts[1]=="nestlocal-armv7" and re.fullmatch("[0-9a-f]{64}",parts[0])
                and sha(daemon)==parts[0], "daemon checksum mismatch")
        expected = parts[0]
        recipe = limited(DIR/"nlclient-6.4-8.recipe",MAX_JOURNAL)
        require(sha(recipe)==RECIPE,"recipe checksum mismatch")
    host = input_ip()
    if operation == "install":
        installed, original = get_native(host)
        candidate, journal = prepare(installed, original, recipe)
        original_hash, managed_hash = sha(original), sha(journal)
        print(f"Verified stock SHA256: {STOCK}\nVerified candidate SHA256: {MANAGED}\nVerified reconstructed journal content SHA256: {RAW}")
        print("Offline patching and reverse verification passed; no thermostat changes made.")
        stream = io.BytesIO()
        with tarfile.open(fileobj=stream,mode="w",format=tarfile.USTAR_FORMAT) as tar:
            for name,data in (("nlclient.candidate",candidate),("nlclient.undo.gz",journal),("nestlocal-armv7",daemon)):
                item=tarfile.TarInfo(name)
                item.size=len(data)
                item.mode=0o600
                tar.addfile(item,io.BytesIO(data))
        archive=stream.getvalue()
    confirm={"install":"DEPLOY","rollback":"ROLLBACK","verify":"VERIFY"}[operation]
    if input(f"Type {confirm} to {operation} on {host}: ") != confirm:
        return 1
    remote=(f"operation={operation}; expected={expected}; original_journal={original_hash}; managed_journal={managed_hash}; archive_bytes={len(archive)}\n"
            + (DIR/"remote-deploy.sh").read_text(encoding="utf-8"))
    print("Read-only verification." if operation=="verify" else "A successful operation schedules a normal reboot.")
    wake()
    result=subprocess.run(ssh_args(host)+[remote],input=archive)
    if result.returncode:
        print("Check remote output and physical operation; do not blindly retry.",file=sys.stderr)
    return result.returncode

if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ValueError, OSError, EOFError, tarfile.TarError, struct.error) as e:
        print(f"ERROR: {e}",file=sys.stderr)
        sys.exit(1)
