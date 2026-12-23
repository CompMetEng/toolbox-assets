#!/usr/bin/env python3
"""Build the shared library of the PolytopeSampler solver and pack the bundle ZIP files.

The C++ solver in <source>/solver (made by prepare_polytope_source.py) is compiled with
the system compiler into one shared library per lane count (SIMD length 0, 1 and 4) and
instruction set, which Python loads with ctypes (the C interface is polytope_solver_c.h).

Files per bundle:

  x86_64 (Linux, Windows, Intel macOS)  libpolytopesolver{0,1,4}.<ext>     AVX2 and FMA
                                        libpolytopesolver{0,1,4}SSE.<ext>  no AVX
  Apple silicon                         libpolytopesolver{0,1,4}.<ext>     plain arrays, no AVX

plus VERSION, LICENSE, COPYING-qd, COPYING-amd, COPYING-metis and README.txt. <ext> is so, dylib or dll. On Intel macOS the
files named for AVX2 are built without AVX2 instructions (the AVX2 build crashed on memory that
macOS does not align to 32 bytes). Every library exports polytope_cpu_features and
polytope_cpu_supports_avx2, so the choice between the two files needs no separate program.

ZIP files, written to <out>/dist:

  polytopesolver-<version>-<platform>.zip          serial build (every platform)
  polytopesolver-openmp-<version>-<platform>.zip   OpenMP build (Linux x86_64 with g++)

Platforms: linux-x86_64, macos-arm64, macos-x86_64, windows-x86_64.

Compilers: g++ and gcc on Linux, clang++ and clang on macOS, MSVC (cl) on Windows (cl must be on the PATH,
for example after vcvars64.bat). The C++ compiler can be set with --cxx and the C compiler with --cc.
The ordering code (SuiteSparse AMD and METIS, plain C, in solver/order) is compiled once as C and linked into
every library; it exports polytope_order.

With --prebuilt <folder> nothing is compiled: the libraries are taken from <folder>/serial and
<folder>/openmp (Linux only; the lib folder that build_polytopesampler_linux_manylinux.sh writes, with
the compiler text in <folder>/compiler.txt), loaded, tested and packed.

Usage:
  python build_polytope_library.py --source <folder of prepare_polytope_source.py> --out <folder> --version <version> [--openmp auto|on|off] [--prebuilt <folder>]
"""
import argparse
import ctypes
import hashlib
import json
import os
import platform
import shutil
import subprocess
import sys
import zipfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

LANES = (0, 1, 4)
QD_SOURCES = ("util.cc", "bits.cc", "dd_real.cc", "dd_const.cc", "qd_real.cc", "qd_const.cc")
# C sources of the ordering functions (solver/order): AMD of SuiteSparse and METIS with the part of GKlib it needs
AMD_SOURCES = ("amd_1", "amd_2", "amd_aat", "amd_control", "amd_defaults", "amd_info", "amd_order", "amd_postorder",
               "amd_post_tree", "amd_preprocess", "amd_valid", "amd_version", "amd_l1", "amd_l2", "amd_l_aat",
               "amd_l_control", "amd_l_defaults", "amd_l_info", "amd_l_order", "amd_l_postorder", "amd_l_post_tree",
               "amd_l_preprocess", "amd_l_valid", "SuiteSparse_config")
POLYTOPE_CPU_AVX2_BITS = (1 << 6) | (1 << 7) | (1 << 9)  # AVX2, FMA, OS_AVX


def detect_platform():
    machine = platform.machine().lower()
    if sys.platform.startswith("linux"):
        if machine not in ("x86_64", "amd64"):
            sys.exit("Linux on %s is not supported" % machine)
        return "linux-x86_64", "Linux x86_64", "so"
    if sys.platform == "darwin":
        if machine == "arm64":
            return "macos-arm64", "macOS on Apple silicon (arm64)", "dylib"
        if machine in ("x86_64", "amd64"):
            return "macos-x86_64", "macOS on Intel processors (x86_64)", "dylib"
    if sys.platform in ("win32", "cygwin") and machine in ("amd64", "x86_64"):
        return "windows-x86_64", "Windows x86_64", "dll"
    sys.exit("unsupported platform %s %s" % (sys.platform, machine))


def run(cmd, cwd=None):
    printable = " ".join('"%s"' % c if " " in c else c for c in cmd)
    print(printable, flush=True)
    res = subprocess.run(cmd, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, universal_newlines=True)
    if res.stdout.strip():
        print(res.stdout, flush=True)
    if res.returncode != 0:
        raise RuntimeError("command failed with exit code %d: %s" % (res.returncode, printable))
    return res.stdout


def compiler_family(cxx):
    out = subprocess.run([cxx, "--version"], stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                         universal_newlines=True).stdout
    first = out.splitlines()[0] if out.strip() else cxx
    if "clang" in out.lower():
        return "clang", first
    return "gnu", first


class Builder:
    def __init__(self, plat, ext, cxx, solver_dir, work, cc=None):
        self.plat, self.ext, self.cxx = plat, ext, cxx
        self.cc = cc or {"g++": "gcc", "clang++": "clang", "cl": "cl"}.get(os.path.basename(cxx).lower().replace(".exe", ""), "cc")
        self.order_objects = []
        self.solver = solver_dir
        self.work = work
        if os.path.basename(cxx).lower() in ("cl", "cl.exe"):
            self.family = "msvc"
            self.compiler_text = "MSVC (cl)"
        else:
            self.family, self.compiler_text = compiler_family(cxx)
        self.is_arm = plat == "macos-arm64"
        if self.family == "gnu":
            self.optim = ["-O2", "-DNDEBUG", "-fno-predictive-commoning"]
            self.avx = ["-mavx2", "-mfma"]
        elif self.family == "clang":
            self.optim = ["-O2", "-DNDEBUG"]
            self.avx = ["-mavx2", "-mfma"]
        else:
            self.optim = ["/O2", "/DNDEBUG"]
            self.avx = ["/arch:AVX2"]
        if plat == "macos-x86_64":
            self.avx = []  # the AVX2 files are built without AVX2 instructions on Intel macOS
        self.cpu_object = None

    def variants(self):
        """(file suffix, architecture flags, description)"""
        if self.is_arm:
            return [("", [], "plain arrays, no SIMD flags (Apple silicon)")]
        avx_text = "AVX2 and FMA (%s)" % " ".join(self.avx) if self.avx else "no AVX2 instructions (Intel macOS)"
        return [("", self.avx, avx_text), ("SSE", [], "SSE only")]

    def flag_text(self, omp):
        flags = " ".join(self.optim)
        if omp:
            flags += " -fopenmp"
        return flags

    def sources(self):
        qd = self.solver / "qd"
        return [self.solver / "PackedCholC.cpp", self.solver / "PolytopeOrderC.cpp"] + [qd / f for f in QD_SOURCES]

    def order_sources(self):
        """(source, include folders) of the C files of AMD and METIS."""
        order = self.solver / "order"
        amd = order / "amd"
        metis = order / "metis"
        files = [amd / (n + ".c") for n in AMD_SOURCES]
        files += sorted((metis / "libmetis").glob("*.c")) + sorted((metis / "GKlib").glob("*.c"))
        incs = [amd, metis / "include", metis / "libmetis", metis / "GKlib"]
        return files, incs

    def build_order_objects(self):
        """AMD and METIS are compiled once, as C, without AVX flags and without OpenMP, and linked into every library."""
        out = self.work / "order"
        out.mkdir(parents=True, exist_ok=True)
        files, incs = self.order_sources()
        jobs = []
        for f in files:
            if self.family == "msvc":
                obj = out / (f.parent.name + "_" + f.stem + ".obj")
                cmd = [self.cc, "/nologo", "/c", "/TC"] + self.optim + ["/DWIN32", "/DMSC", "/DNTIMER", "/D_CRT_SECURE_NO_DEPRECATE", "/DUSE_GKREGEX",
                       "/D__thread=__declspec(thread)", "/D_USE_MATH_DEFINES"] + ["/I" + str(i) for i in incs] + ["/Fo" + str(obj), str(f)]
            else:
                obj = out / (f.parent.name + "_" + f.stem + ".o")
                cmd = [self.cc, "-c", "-std=gnu99", "-fPIC", "-fvisibility=hidden", "-DLINUX", "-D_FILE_OFFSET_BITS=64",
                       "-D_GNU_SOURCE", "-w"] + self.optim + ["-I" + str(i) for i in incs] + ["-o", str(obj), str(f)]
            jobs.append((cmd, obj))
        with ThreadPoolExecutor(max_workers=os.cpu_count() or 2) as pool:
            list(pool.map(lambda j: run(j[0]), jobs))
        self.order_objects = [j[1] for j in jobs]

    def build_cpu_object(self):
        """The feature detection is compiled without AVX flags and linked into every library."""
        out = self.work / "cpu"
        out.mkdir(parents=True, exist_ok=True)
        src = self.solver / "PolytopeCpuC.cpp"
        if self.family == "msvc":
            obj = out / "PolytopeCpuC.obj"
            run([self.cxx, "/nologo", "/c", "/EHsc"] + self.optim + ["/I" + str(self.solver), "/Fo" + str(obj), str(src)])
        else:
            obj = out / "PolytopeCpuC.o"
            run([self.cxx, "-c", "-std=c++17", "-fPIC"] + self.optim + ["-I" + str(self.solver), "-o", str(obj), str(src)])
        self.cpu_object = obj

    def build_library(self, lanes, suffix, arch, omp, outdir):
        name = "libpolytopesolver%d%s.%s" % (lanes, suffix, self.ext)
        target = outdir / name
        srcs = [str(s) for s in self.sources()]
        if self.family == "msvc":
            objdir = outdir / ("obj_%d%s" % (lanes, suffix))
            objdir.mkdir(parents=True, exist_ok=True)
            cmd = ([self.cxx, "/nologo", "/LD", "/EHsc", "/DSIMD_LEN=%d" % lanes, "/I" + str(self.solver)] + self.optim + arch
                   + srcs + [str(self.cpu_object)] + [str(o) for o in self.order_objects]
                   + ["/Fo" + str(objdir) + os.sep, "/Fe" + str(target)])
        else:
            cmd = [self.cxx, "-std=c++17", "-fPIC", "-DSIMD_LEN=%d" % lanes, "-I" + str(self.solver)] + self.optim + arch
            if omp:
                cmd.append("-fopenmp")
            cmd += srcs + [str(self.cpu_object)] + [str(o) for o in self.order_objects]
            if self.plat.startswith("macos"):
                cmd += ["-dynamiclib", "-install_name", "@rpath/" + name]
            else:
                cmd += ["-shared"]
            cmd += ["-o", str(target)]
        run(cmd)
        if not target.is_file():
            raise RuntimeError("the compiler produced no %s" % name)
        return name


def smoke_test(outdir, names, omp, avx_instructions):
    """Loads every library and runs a small system through it (a few of the commands).

    The files with AVX2 names are loaded but not run on a processor without AVX2 when they
    contain AVX2 instructions (avx_instructions)."""
    for name in names:
        path = str(outdir / name)
        lib = ctypes.CDLL(path)
        lib.polytope_cpu_features.restype = ctypes.c_uint32
        features = lib.polytope_cpu_features()
        avx2_ok = (features & POLYTOPE_CPU_AVX2_BITS) == POLYTOPE_CPU_AVX2_BITS
        is_avx_file = not name[len("libpolytopesolver"):].split(".")[0].endswith("SSE")
        if is_avx_file and avx_instructions and not avx2_ok:
            print("smoke %s: loaded; not run, this processor has no AVX2" % name)
            continue
        simd, lanes, has_omp = ctypes.c_int(), ctypes.c_int(), ctypes.c_int()
        assert lib.polytope_solver_abi_version() == 1, name
        lib.polytope_solver_info(ctypes.byref(simd), ctypes.byref(lanes), ctypes.byref(has_omp))
        digits = name[len("libpolytopesolver"):].split(".")[0].replace("SSE", "")
        assert simd.value == int(digits), "%s reports SIMD length %d" % (name, simd.value)
        assert bool(has_omp.value) == omp, "%s: OpenMP is %d, expected %d" % (name, has_omp.value, omp)
        k = lanes.value
        # A = [I 0] with 3 rows and 5 columns: A diag(w) A' = diag(w[0:3])
        i64 = ctypes.c_int64
        col_ptr = (i64 * 6)(0, 1, 2, 3, 3, 3)
        row_idx = (i64 * 3)(0, 1, 2)
        vals = (ctypes.c_double * 3)(1.0, 1.0, 1.0)
        handle = ctypes.c_void_p()
        err = ctypes.create_string_buffer(256)
        rc = lib.polytope_solver_new(i64(3), i64(5), col_ptr, row_idx, vals, ctypes.c_uint64(1), ctypes.byref(handle), err, 256)
        assert rc == 0, "%s: new failed: %s" % (name, err.value.decode())
        w = (ctypes.c_double * (5 * k))(*([2.0] * (5 * k)))
        acc = (ctypes.c_double * k)()
        rc = lib.polytope_solver_decompose(handle, w, acc, err, 256)
        assert rc == 0, "%s: decompose failed: %s" % (name, err.value.decode())
        ld = (ctypes.c_double * k)()
        rc = lib.polytope_solver_logdet(handle, ld, err, 256)
        assert rc == 0, "%s: logdet failed: %s" % (name, err.value.decode())
        expected = 3 * 0.6931471805599453
        assert all(abs(ld[i] - expected) < 1e-12 for i in range(k)), "%s: logdet %s" % (name, list(ld))
        lib.polytope_solver_set_threads(handle, 3)
        nt = ctypes.c_int()
        lib.polytope_solver_get_threads(handle, ctypes.byref(nt))
        want = min(3, k) if omp else 1
        assert nt.value == want, "%s: %d threads after set_threads(3), expected %d" % (name, nt.value, want)
        lib.polytope_solver_delete(handle)
        # orders of a 5-vertex path (symmetric pattern with diagonal): both must be permutations
        cp = (i64 * 6)(0, 2, 5, 8, 11, 13)
        ri = (i64 * 13)(0, 1, 0, 1, 2, 1, 2, 3, 2, 3, 4, 3, 4)
        for method in (0, 1):
            perm = (i64 * 5)()
            rc = lib.polytope_order(i64(5), cp, ri, method, None, perm, err, 256)
            assert rc == 0, "%s: polytope_order(%d) failed: %s" % (name, method, err.value.decode())
            assert sorted(perm) == [0, 1, 2, 3, 4], "%s: order %d is %s" % (name, method, list(perm))
        print("smoke %s: loads, logdet ok, openmp %d, threads %d after set_threads(3)" % (name, has_omp.value, nt.value))
        del lib


def readme_text(kind_text, plat_text, version, compiler_text, flag_text, variants):
    vtext = "; ".join(v[2] for v in variants)
    return (
        "PolytopeSampler solver library, %s build for %s, version %s\n\n"
        "Shared libraries of the solver of the PolytopeSampler package (constrained Riemannian Hamiltonian\n"
        "Monte Carlo; https://github.com/ConstrainedSampler/PolytopeSamplerMatlab, commit f85505c,\n"
        "GNU General Public License v3, see LICENSE). The double-double arithmetic is the QD\n"
        "library (see COPYING-qd). The ordering functions are SuiteSparse AMD (BSD 3-clause, COPYING-amd)\n"
        "and METIS 5.1.0 with GKlib (Apache License 2.0, COPYING-metis).\n\n"
        "The libraries have a C interface (header polytope_solver_c.h) that Python loads with ctypes;\n"
        "polytope_order gives the AMD and nested dissection orders that MATLAB's amd and dissect give.\n"
        "The files are named libpolytopesolver<L><SSE>, where L is the lane count (0 and 1: one lane,\n"
        "4: four lanes) and SSE marks the build without AVX. Every library exports polytope_cpu_features\n"
        "and polytope_cpu_supports_avx2; load an SSE file first on x86_64 to ask whether the AVX2\n"
        "file can run.\n\n"
        "The C++ source of these files is in https://github.com/CompMetEng/toolbox-assets: the upstream\n"
        "solver in third_party/PolytopeSamplerMatlab with the patch in polytope-solver (the changes made for\n"
        "RAVEN), the C interface in polytope-solver, and AMD and METIS in third_party/order;\n"
        "scripts/prepare_polytope_source.py assembles it. polytope-solver/README.md describes the interface.\n\n"
        "Built with %s, flags %s; SIMD variants: %s.\n"
    ) % (kind_text, plat_text, version, compiler_text, flag_text, vtext)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--source", required=True, help="folder made by prepare_polytope_source.py (solver/ and LICENSE)")
    ap.add_argument("--out", required=True, help="output folder (work/ and dist/ are made in it)")
    ap.add_argument("--version", required=True, help="content of VERSION and part of the ZIP names")
    ap.add_argument("--openmp", choices=("auto", "on", "off"), default="auto",
                    help="build the OpenMP bundle where it is supported (Linux x86_64 with g++)")
    ap.add_argument("--prebuilt", default=None,
                    help="folder with serial/ and openmp/ libraries and compiler.txt made outside this script (Linux only)")
    ap.add_argument("--cxx", default=None, help="C++ compiler (default g++ on Linux, clang++ on macOS, cl on Windows)")
    ap.add_argument("--cc", default=None, help="C compiler for the ordering code (default gcc on Linux, clang on macOS, cl on Windows)")
    ap.add_argument("--jobs", type=int, default=os.cpu_count() or 2, help="number of compilations at the same time")
    args = ap.parse_args()

    plat, plat_text, ext = detect_platform()
    pkg = Path(args.source).resolve()
    solver = pkg / "solver"
    for f in ("PackedCholC.cpp", "PolytopeCpuC.cpp", "PolytopeOrderC.cpp", "polytope_solver_c.h"):
        if not (solver / f).is_file():
            sys.exit("no %s in %s" % (f, solver))
    out = Path(args.out).resolve()
    work, dist = out / "work", out / "dist"
    dist.mkdir(parents=True, exist_ok=True)

    cxx = args.cxx or {"linux": "g++", "darwin": "clang++", "win32": "cl"}.get(
        "linux" if sys.platform.startswith("linux") else sys.platform, "c++")
    b = Builder(plat, ext, cxx, solver, work, args.cc)
    prebuilt = Path(args.prebuilt).resolve() if args.prebuilt else None
    if prebuilt is not None:
        if plat != "linux-x86_64":
            sys.exit("--prebuilt is for Linux x86_64 only")
        b.compiler_text = (prebuilt / "compiler.txt").read_text().strip()
    print("platform %s, compiler %s (%s)" % (plat, b.compiler_text, "prebuilt in %s" % prebuilt if prebuilt else cxx), flush=True)

    can_omp = plat == "linux-x86_64" and b.family == "gnu"
    if args.openmp == "on" and not can_omp:
        sys.exit("the OpenMP build is defined for Linux x86_64 with g++ only")
    kinds = ["serial"] + (["openmp"] if can_omp and args.openmp != "off" else [])
    if prebuilt is not None:
        missing = [k for k in kinds if not (prebuilt / k).is_dir()]
        if "serial" in missing or (missing and args.openmp == "on"):
            sys.exit("no %s folder in %s" % (" or ".join(missing), prebuilt))
        kinds = [k for k in kinds if k not in missing]

    if work.exists():
        shutil.rmtree(work)
    work.mkdir(parents=True)
    if prebuilt is None:
        b.build_cpu_object()
    b.build_order_objects()
    result = []
    for kind in kinds:
        omp = kind == "openmp"
        variants = b.variants()
        jobs = [(k, v[0], v[1]) for v in variants for k in LANES]
        if prebuilt is not None:
            libdir = prebuilt / kind
            names = ["libpolytopesolver%d%s.%s" % (k, s, ext) for k, s, _ in jobs]
            absent = [n for n in names if not (libdir / n).is_file()]
            if absent:
                sys.exit("%s lacks %s" % (libdir, " ".join(absent)))
        else:
            libdir = work / kind
            libdir.mkdir(parents=True, exist_ok=True)
            with ThreadPoolExecutor(max_workers=max(1, args.jobs)) as pool:
                futures = [pool.submit(b.build_library, k, s, a, omp, libdir) for k, s, a in jobs]
                names = [f.result() for f in futures]
        smoke_test(libdir, names, omp, bool(b.avx) and not b.is_arm)

        asset = "polytopesolver%s-%s-%s.zip" % ("-openmp" if omp else "", args.version, plat)
        stage = out / ("stage_" + kind)
        if stage.exists():
            shutil.rmtree(stage)
        stage.mkdir()
        for n in sorted(names):
            shutil.copy2(libdir / n, stage / n)
        (stage / "VERSION").write_text(args.version + "\n")
        shutil.copy2(pkg / "LICENSE", stage / "LICENSE")
        shutil.copy2(solver / "qd" / "COPYING", stage / "COPYING-qd")
        shutil.copy2(solver / "order" / "amd" / "COPYING", stage / "COPYING-amd")
        shutil.copy2(solver / "order" / "metis" / "COPYING", stage / "COPYING-metis")
        (stage / "README.txt").write_text(readme_text(
            "OpenMP" if omp else "serial", plat_text, args.version, b.compiler_text, b.flag_text(omp), variants))
        members = sorted(names) + ["VERSION", "LICENSE", "COPYING-qd", "COPYING-amd", "COPYING-metis", "README.txt"]
        zip_path = dist / asset
        if zip_path.exists():
            zip_path.unlink()
        with zipfile.ZipFile(zip_path, "w", zipfile.ZIP_DEFLATED) as z:
            for m in members:
                z.write(stage / m, m)
        shutil.rmtree(stage)
        with zipfile.ZipFile(zip_path) as z:
            got = sorted(z.namelist())
        assert got == sorted(members), "the ZIP %s holds %s, not %s" % (asset, got, sorted(members))
        data = zip_path.read_bytes()
        print("bundle %s: %d bytes, members: %s" % (asset, len(data), " ".join(members)), flush=True)
        result.append({"kind": kind, "file": asset, "bytes": len(data), "sha256": hashlib.sha256(data).hexdigest(),
                       "members": members, "platform": plat, "compiler": b.compiler_text, "flags": b.flag_text(omp)})
    (dist / ("bundles-%s.json" % plat)).write_text(json.dumps(result, indent=1) + "\n")


if __name__ == "__main__":
    main()
