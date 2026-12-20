#!/usr/bin/env python3
"""Assemble the C++ source of the PolytopeSampler solver for the build scripts.

The folder <out>/solver is made from, in this order:
  third_party/PolytopeSamplerMatlab/solver   upstream solver folder (commit f85505c), unchanged
  polytope-solver/polytopesampler-solver-raven.patch   applied to it (OpenMP lanes, per-lane seeds, no AVX
                                                       header on Apple silicon)
  polytope-solver/*.cpp, *.h                 the C interface of the solver and the feature detection
  third_party/order                          SuiteSparse AMD and METIS with the part of GKlib it needs
<out>/LICENSE is the licence of the upstream package.

usage: python prepare_polytope_source.py <out>
"""
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    out = Path(sys.argv[1]).resolve()
    if out.exists():
        shutil.rmtree(out)
    up = ROOT / "third_party" / "PolytopeSamplerMatlab"
    shutil.copytree(up / "solver", out / "solver")
    shutil.copy2(up / "LICENSE", out / "LICENSE")
    patch = ROOT / "polytope-solver" / "polytopesampler-solver-raven.patch"
    # git apply needs no repository and is the same program on every runner
    subprocess.run(["git", "apply", "--whitespace=nowarn", str(patch)], cwd=out, check=True)
    for f in sorted((ROOT / "polytope-solver").iterdir()):
        if f.suffix in (".cpp", ".h"):
            shutil.copy2(f, out / "solver" / f.name)
    shutil.copytree(ROOT / "third_party" / "order", out / "solver" / "order")
    print("source assembled in %s" % out)


if __name__ == "__main__":
    main()
