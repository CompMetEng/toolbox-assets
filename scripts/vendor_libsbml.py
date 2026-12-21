#!/usr/bin/env python3
"""Copy the sources for the libSBML MATLAB interface into third_party/.

The build of the libSBML MATLAB interface (workflow build-libsbml-mex.yml) compiles from the
sources in this repository. This script fetches the release archives that are pinned below,
checks their SHA-256 sums, and copies the parts that the build needs:

  third_party/libsbml  libSBML core, the MATLAB binding and the CMake files; no other language
                       binding, no tests, no documentation, no examples
  third_party/expat    Expat, the XML parser that libSBML is linked with
  third_party/zlib     zlib, for compressed SBML files

Run from the root of the repository:

    python3 -I scripts/vendor_libsbml.py --dry-run
    python3 -I scripts/vendor_libsbml.py

--dry-run downloads and checks the archives and lists what would be written. The folders in
third_party are replaced as a whole, so that a file removed upstream is also removed here. To move
to a new version, change SOURCES, run the script and review `git diff --stat`.
"""
from __future__ import annotations

import argparse
import hashlib
import shutil
import sys
import tarfile
import tempfile
import urllib.request
from pathlib import Path

SOURCES = {
    "libsbml": {
        "url": "https://github.com/sbmlteam/libsbml/archive/refs/tags/v5.22.0.tar.gz",
        "sha256": "6e873d9455ebb922e81e12ad7f16bd7f21a01851e973c5ee8118cc62842a6869",
        # folder names that are dropped wherever they occur
        "drop_dirs": {"test", "tests", "docs", "doc", "examples", "dev", "macosx", "config", "m4",
                      "csharp", "java", "javascript", "octave", "perl", "php", "python", "r",
                      "ruby", "swig"},
        # file names (glob patterns) dropped at the top level
        "drop_top": {"configure*", "aclocal.m4", "acinclude.m4", "autogen.sh", "libtoolize.sh",
                     "Makefile.in", "libsbml.spec.in", "conanfile.txt", "*.md", "artefacts.md",
                     "*.html", "README-code-from-svn.txt"},
        # CPack reads these files when CMake configures
        "keep_files": {"README.md", "FUNDING.txt"},
    },
    "expat": {
        "url": "https://github.com/libexpat/libexpat/releases/download/R_2_11_0/expat-2.11.0.tar.gz",
        "sha256": "b3e3fcbb629e4d357a9cc0af5b146b85959bcf1cefe87e529d2c0a9234be737f",
        "drop_dirs": {"doc", "examples", "tests", "fuzz", "xmlwf", "conftools", "m4", "win32"},
        "drop_top": {"configure*", "aclocal.m4", "acinclude.m4", "buildconf.sh", "Makefile.*",
                     "run.sh.in", "test-driver-wrapper.sh", "fix-xmltest-log.sh", "gennmtab",
                     "*.md", "expat.pc.in", "expat_config.h.in"},
    },
    "zlib": {
        "url": "https://github.com/madler/zlib/releases/download/v1.4/zlib-1.4.tar.gz",
        "sha256": "02dd159783677a749c04adbdd02b55b8a2bcc7e054f51b76b549199a916ad584",
        "drop_dirs": {"contrib", "examples", "test", "amiga", "msdos", "os400", "qnx", "old",
                      "watcom", "nintendods", "treebuild"},
        "drop_top": {"configure", "Makefile.in", "FAQ", "INDEX", "BUILD.bazel", "MODULE.bazel",
                     "WORKSPACE.bazel", "make_vms.com", "ChangeLog", "*.pdf"},
        # the CMake file of zlib adds this folder; it builds nothing unless an option is set
        "keep_files": {"contrib/CMakeLists.txt"},
    },
}


def fetch(url: str, dest: Path) -> bytes:
    with urllib.request.urlopen(url, timeout=300) as resp:  # noqa: S310 (pinned URLs)
        data = resp.read()
    dest.write_bytes(data)
    return data


def keep(rel: Path, spec: dict) -> bool:
    if rel.as_posix() in spec.get("keep_files", ()):
        return True
    parts = rel.parts
    if any(p in spec["drop_dirs"] for p in parts[:-1]):
        return False
    if len(parts) == 1 and any(rel.match(pat) for pat in spec["drop_top"]):
        return False
    if len(parts) > 1 and parts[0] in spec["drop_dirs"]:
        return False
    return True


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--dry-run", action="store_true", help="download and check, list, write nothing")
    ap.add_argument("--root", type=Path, default=Path.cwd(), help="repository root (default: cwd)")
    args = ap.parse_args()
    third = args.root / "third_party"
    status = 0
    with tempfile.TemporaryDirectory() as tmp:
        for name, spec in SOURCES.items():
            work = Path(tmp) / name
            work.mkdir()
            archive = work / "archive.tar.gz"
            data = fetch(spec["url"], archive)
            got = hashlib.sha256(data).hexdigest()
            if got != spec["sha256"]:
                print(f"{name}: SHA-256 {got} differs from the pinned {spec['sha256']}", file=sys.stderr)
                status = 1
                continue
            with tarfile.open(archive) as tf:
                tf.extractall(work / "x", filter="data")
            top = next((work / "x").iterdir())
            files = [p for p in sorted(top.rglob("*")) if p.is_file() and keep(p.relative_to(top), spec)]
            size = sum(p.stat().st_size for p in files)
            print(f"{name}: {len(files)} files, {size / 1e6:.1f} MB from {spec['url']}")
            if args.dry_run:
                continue
            dest = third / name
            if dest.exists():
                shutil.rmtree(dest)
            for p in files:
                target = dest / p.relative_to(top)
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(p, target)
            (dest / "SOURCE.txt").write_text(f"{spec['url']}\nsha256 {spec['sha256']}\n")
    return status


if __name__ == "__main__":
    sys.exit(main())
