#!/usr/bin/env python3
"""Assemble the complete Windows testing ZIP from a reviewed CI artifact and
a locally held, private native undo journal. Never upload the input journal.
"""
import argparse
import hashlib
import re
import runpy
from pathlib import Path, PurePosixPath
from zipfile import ZipFile, ZIP_DEFLATED

RECIPE = "nlclient-6.4-8.recipe"
REQUIRED = {
    "nestlocal-armv7", "nestlocal-armv7.sha256", "source-commit.txt",
    "deploy.ps1", "rollback.ps1", "remote-deploy.sh", "native-journal.ps1",
    "apply-recipe.ps1", "README.md", "LICENSE", "nest-learning-thermostat.mjs",
    "deploy.sh", "rollback.sh", "deploy_linux.py",
}

def sha(data):
    return hashlib.sha256(data).hexdigest()

def package(artifact, private_journal, output, source_commit, reviewed_daemon):
    if not re.fullmatch(r"[0-9a-f]{64}", reviewed_daemon):
        raise ValueError("expected exact reviewed daemon checksum")
    if not re.fullmatch(r"[0-9a-f]{40}", source_commit):
        raise ValueError("expected exact reviewed source commit")
    if output.exists() or output.with_name(output.name + ".sha256").exists():
        raise ValueError("output exists; refusing to overwrite")
    generator = runpy.run_path(str(Path(__file__).with_name("make-forward-recipe.py")))
    recipe = generator["recipe_from_journal"](private_journal)
    with ZipFile(artifact) as src:
        names = src.namelist()
        if len(set(names)) != len(names):
            raise ValueError("duplicate ZIP members")
        if not REQUIRED.issubset(names):
            raise ValueError("incomplete CI artifact")
        if src.read("source-commit.txt").decode().strip() != source_commit:
            raise ValueError("source commit mismatch")
        declared = src.read("nestlocal-armv7.sha256").decode().split()
        if declared != [reviewed_daemon, "nestlocal-armv7"] or sha(src.read("nestlocal-armv7")) != reviewed_daemon:
            raise ValueError("daemon differs from reviewed binary")
        # Only the explicitly listed runtime and user files go into the
        # public ZIP. Never include private images, journals or dev tools.
        companions = []
        for name in names:
            p = PurePosixPath(name)
            if (name.startswith("custom_components/unfr0zen_matter/")
                    and not name.endswith("/") and ".." not in p.parts
                    and p.suffix in (".py", ".json")):
                companions.append(name)
        if "custom_components/unfr0zen_matter/manifest.json" not in companions:
            raise ValueError("Matter companion missing")
        if RECIPE.encode() not in src.read("deploy.ps1") or b"apply-recipe.ps1" not in src.read("deploy.ps1"):
            raise ValueError("installer is not the forward-recipe variant")
        with ZipFile(output, "x", compression=ZIP_DEFLATED, compresslevel=9) as dst:
            for name in sorted(REQUIRED | set(companions)):
                dst.writestr(name, src.read(name))
            dst.writestr(RECIPE, recipe)
    with ZipFile(output) as check:
        if check.testzip() is not None or check.read(RECIPE) != recipe:
            raise ValueError("assembled ZIP verification failed")
    checksum = sha(output.read_bytes())
    with output.with_name(output.name + ".sha256").open("x") as f:
        f.write(checksum + "  " + output.name + "\n")
    print("Verified package SHA256:", checksum)

if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("ci_artifact", type=Path)
    p.add_argument("private_journal", type=Path)
    p.add_argument("output", type=Path)
    p.add_argument("--source-commit", required=True)
    p.add_argument("--daemon-sha256", required=True)
    a = p.parse_args()
    package(a.ci_artifact, a.private_journal, a.output, a.source_commit, a.daemon_sha256)
