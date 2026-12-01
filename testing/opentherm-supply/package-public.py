#!/usr/bin/env python3
"""Package a complete release from CI-built open-source objects and daemon.
No private inputs, repository secret, recipe, journal, or firmware image.
"""
import argparse
import hashlib
import re
from pathlib import Path
from zipfile import ZipFile, ZIP_DEFLATED
from local_native import verify_objects

REQUIRED = {
    "nestlocal-armv7", "nestlocal-armv7.sha256", "source-commit.txt",
    "deploy.ps1", "rollback.ps1", "remote-deploy.sh", "native-journal.ps1",
    "local-native.ps1", "local_native.py", "native-profile.json", "apply-local.ps1", "prepare.ps1",
    "README.md", "LICENSE", "nest-learning-thermostat.mjs",
    "deploy.sh", "rollback.sh", "deploy_linux.py",
    "normal/custom-screen.o", "managed/managed-custom-screen.o",
}

def sha(data):
    return hashlib.sha256(data).hexdigest()

def check(ok, message):
    if not ok:
        raise ValueError(message)

def package(build, output, source_commit):
    checksum_file=output.with_name(output.name+".sha256")
    check(re.fullmatch(r"[0-9a-f]{40}",source_commit),"expected source commit")
    check(not output.exists() and not checksum_file.exists(),"output already exists")
    check((build/"source-commit.txt").read_text().strip()==source_commit,"source commit mismatch")
    declared=(build/"nestlocal-armv7.sha256").read_text().split()
    check(len(declared)==2 and declared[1]=="nestlocal-armv7"
          and re.fullmatch(r"[0-9a-f]{64}",declared[0])
          and sha((build/"nestlocal-armv7").read_bytes())==declared[0],"daemon checksum mismatch")
    verify_objects((build/"normal/custom-screen.o").read_bytes(),(build/"managed/managed-custom-screen.o").read_bytes())
    companions=set()
    for p in (build/"custom_components/unfr0zen_matter").rglob("*"):
        if p.is_file() and p.suffix in (".py",".json"):
            companions.add(p.relative_to(build).as_posix())
    check("custom_components/unfr0zen_matter/manifest.json" in companions,"Matter companion missing")
    names=REQUIRED|companions
    for name in names:
        p=build/name
        check(p.is_file() and not p.is_symlink(),"missing or unsafe member: "+name)
        check(p.resolve().is_relative_to(build.resolve()),"unsafe path: "+name)
    check(b"apply-local.ps1" in (build/"deploy.ps1").read_bytes()
          and b"nlclient-6.4-8.recipe" not in (build/"deploy.ps1").read_bytes()
          and b"from local_native import" in (build/"deploy_linux.py").read_bytes(),
          "installer is not the local generator variant")
    with ZipFile(output,"x",compression=ZIP_DEFLATED,compresslevel=9) as z:
        for name in sorted(names):
            z.writestr(name,(build/name).read_bytes())
    with ZipFile(output) as z:
        check(z.testzip() is None and set(z.namelist())==names,"ZIP verification failed")
    with checksum_file.open("x") as f:
        f.write(sha(output.read_bytes())+"  "+output.name+"\n")
    print("Verified complete release ZIP:",output)

if __name__ == "__main__":
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("build",type=Path)
    p.add_argument("output",type=Path)
    p.add_argument("--source-commit",required=True)
    a=p.parse_args()
    package(a.build,a.output,a.source_commit)
