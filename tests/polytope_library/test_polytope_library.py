#!/usr/bin/env python3
"""Test the shared library of the PolytopeSampler solver against the mex solver.

usage: test_polytope_library.py --lib-dir <folder with libpolytopesolver*> [--reference reference.mat]
                                [--openmp] [--json result.json]

reference.mat comes from make_reference.m (the mex solver run on small random systems). For
every lane count (0, 1, 4), instruction set file and case the test decomposes the same
systems and compares decompose accuracy class, logdet, solve, leverageScoreComplement,
diagL, the factor L and the decompose counts with the mex results. It also checks the solver
against dense numpy for lanes in double precision, the sketched leverage score, error codes,
handle reuse and, with --openmp, the thread commands and bitwise equal results for 1 and 4 threads.

Tolerances (relative max-norm error, max|a - b| / max|b|; for logdet the relative error):
  lanes that run in double-double precision (the mex counts a double-double factorisation): 1e-12.
    The library and the mex file run the same templated code, and double-double arithmetic is
    deterministic, so the results differ only by the final rounding to double (1e-16) times the
    conditioning of the output map. The test systems have condition numbers up to 1e14, and a
    double-double number has a precision of 1e-32, so the error of the double-double result
    itself is about 1e-18 and the rounding to double dominates.
  lanes that run in double precision and have a condition number below 1e6: 1e-9. The two
    builds can contract multiplications and additions differently (AVX2 and FMA against SSE,
    other compilers), which changes the rounding of the factor by a few units of 1e-16; the
    condition number amplifies this to at most 1e-9.
  lanes that run in double precision and have a condition number of 1e6 or more: 10 times the
    accuracy target of the solver (1e-5 at the default target of 1e-6). The solver keeps a
    lane in double precision only when its estimate of the error is below the target, so the
    result of such a lane is guaranteed to that accuracy only, and two builds may differ by
    that much. The estimate comes from a random sketch, which is the reason for the factor 10.
The number of double-double factorisations per lane must be equal to the mex counts.
"""
import argparse
import json
import sys
import time
from pathlib import Path

import numpy as np
import scipy.io
import scipy.sparse as sp

sys.path.insert(0, str(Path(__file__).resolve().parent))
import polytopesolver as ps  # noqa: E402

TOL_DD = 1e-12
TOL_DOUBLE = 1e-9  # double lanes with a condition number below 1e6
ILL_LOG10COND = 6
CASES = (1, 2, 3, 4)
SEED = 123

failures = []
rows = []


def check(ok, text):
    if not ok:
        failures.append(text)
        print("FAIL: " + text, flush=True)


def relerr(a, b):
    a, b = np.asarray(a, dtype=float), np.asarray(b, dtype=float)
    scale = np.max(np.abs(b))
    if scale == 0:
        return float(np.max(np.abs(a)))
    return float(np.max(np.abs(a - b)) / scale)


def to_lanes(a, k):
    """MATLAB array of the mex solver (n x 1 for k = 0, k x n otherwise) -> numpy (n, lanes), lane fastest."""
    a = np.asarray(a, dtype=float)
    if k == 0:
        return np.ascontiguousarray(a.reshape(-1, 1))
    return np.ascontiguousarray(a.reshape(k, -1, order="F").T)


def test_against_mex(lib, ref, tag, per_quantity):
    k = lib.simd_length
    nl = lib.lanes
    for c in CASES:
        pre = "v%d_c%d_" % (k, c)
        A = sp.csc_matrix(ref[pre + "A"])
        target = float(np.ravel(ref[pre + "target"])[0])
        s = lib.solver(A, SEED)
        s.set_accuracy_target(target)
        prev_counts = np.zeros(nl + 1, dtype=np.int64)
        for rnd in (1, 2):
            sfx = "_%d" % rnd
            w = to_lanes(ref[pre + "w" + sfx], k)
            b = to_lanes(ref[pre + "b" + sfx], k)
            acc = s.decompose(w)
            counts = s.decompose_count()
            ref_counts = np.asarray(ref[pre + "counts" + sfx], dtype=float).ravel().astype(np.int64)
            name = "%s k=%d case %d round %d" % (tag, k, c, rnd)
            check(np.array_equal(counts, ref_counts), "%s: decompose counts %s, mex %s" % (name, counts.tolist(), ref_counts.tolist()))
            is_dd = (counts[:nl] - prev_counts[:nl]) > 0
            logcond = np.ravel(ref[pre + "log10cond" + sfx])
            kinds = ["dd" if is_dd[l] else ("double" if logcond[l] < ILL_LOG10COND else "double, ill") for l in range(nl)]
            tols = [TOL_DD if kd == "dd" else (TOL_DOUBLE if kd == "double" else max(TOL_DOUBLE, 10 * target)) for kd in kinds]
            prev_counts = ref_counts
            ref_acc = np.asarray(ref[pre + "acc" + sfx], dtype=float).ravel()
            # the accuracy estimate uses a random sketch; only the decision against the target is compared
            if rnd == 1 and target > 0:
                check(np.array_equal(acc >= target, ref_acc >= target),
                      "%s: accuracy classes differ, library %s, mex %s" % (name, acc, ref_acc))
            outputs = {
                "logdet": (s.logdet().reshape(1, -1), np.asarray(ref[pre + "logdet" + sfx], dtype=float).reshape(1, -1)),
                "solve": (s.solve(b), to_lanes(ref[pre + "x" + sfx], k)),
                "lsc": (s.leverage_score_complement(0), to_lanes(ref[pre + "lsc" + sfx], k)),
                "diagL": (s.diag_l(), to_lanes(ref[pre + "diagL" + sfx], k)),
            }
            for q, (got, want) in outputs.items():
                per_lane = np.array([relerr(got[:, l], want[:, l]) for l in range(nl)])
                for l in range(nl):
                    per_quantity.setdefault((kinds[l], q), []).append((per_lane[l], tols[l]))
                    check(per_lane[l] <= tols[l], "%s lane %d (%s, log10 cond %.1f) %s: relative error %.2e above %.0e"
                          % (name, l, kinds[l], logcond[l], q, per_lane[l], tols[l]))
        for lane in sorted({0, nl - 1}):
            Lref = sp.csc_matrix(ref[pre + ("L0" if lane == 0 else "Llast")])
            L = s.get_l(lane)
            same_pattern = (L.shape == Lref.shape and np.array_equal(L.indptr, Lref.indptr) and np.array_equal(L.indices, Lref.indices))
            check(same_pattern, "%s k=%d case %d: pattern of L (lane %d) differs from the mex factor" % (tag, k, c, lane))
            if same_pattern:
                e = relerr(L.data, Lref.data)
                lane_dd = bool(is_dd[lane])  # decomposition of the last round
                lc = np.ravel(ref[pre + "log10cond_2"])[lane]
                kd = "dd" if lane_dd else ("double" if lc < ILL_LOG10COND else "double, ill")
                tol = TOL_DD if lane_dd else (TOL_DOUBLE if kd == "double" else max(TOL_DOUBLE, 10 * target))
                per_quantity.setdefault((kd, "L"), []).append((e, tol))
                check(e <= tol, "%s k=%d case %d: factor L of lane %d relative error %.2e above %.0e" % (tag, k, c, lane, e, tol))
        s.close()


def test_negative_control(lib, tag, ref, rows_out):
    """The ill-conditioned lanes of case 2 differ from the double-double result when they are solved in
    double precision only: the comparison against the mex solver can tell the two apart."""
    k = lib.simd_length
    if k != 4:
        return
    pre = "v4_c2_"
    A = sp.csc_matrix(ref[pre + "A"])
    w = to_lanes(ref[pre + "w_1"], 4)
    b = to_lanes(ref[pre + "b_1"], 4)
    want = to_lanes(ref[pre + "x_1"], 4)
    logcond = np.ravel(ref[pre + "log10cond_1"])
    s = lib.solver(A, SEED)
    s.set_accuracy_target(1e300)  # no lane is recomputed in double-double precision
    s.decompose(w)
    got = s.solve(b)
    counts = s.decompose_count()
    s.close()
    errs = [relerr(got[:, l], want[:, l]) for l in range(4)]
    check(counts[:4].sum() == 0, "%s: the control run used double-double lanes" % tag)
    check(max(errs[1:]) > 1e-9, "%s: the ill-conditioned lanes in double precision agree with double-double to %.1e; "
          "the comparison cannot tell them apart" % (tag, max(errs[1:])))
    rows_out.append((tag, k, "case 2 log10 condition number, worst lane (MATLAB)", float(logcond.max())))
    rows_out.append((tag, k, "case 2 double against double-double, worst ill lane", max(errs[1:])))


def test_dense(lib, tag):
    """Lanes in double precision against dense numpy on a well-conditioned system."""
    rng = np.random.default_rng(5)
    m, n = 12, 30
    A = sp.random(m, n, density=0.3, random_state=3, format="csc") + sp.hstack([sp.identity(m), sp.csc_matrix((m, n - m))])
    A = sp.csc_matrix(A)
    nl = lib.lanes
    w = 0.5 + rng.random((n, nl))
    b = rng.standard_normal((m, nl))
    s = lib.solver(A, 1)
    s.decompose(w)
    x = s.solve(b)
    ld = s.logdet()
    lsc = s.leverage_score_complement(0)
    Ad = A.toarray()
    worst = 0.0
    for l in range(nl):
        H = Ad @ np.diag(w[:, l]) @ Ad.T
        worst = max(worst, relerr(x[:, l], np.linalg.solve(H, b[:, l])))
        worst = max(worst, abs(ld[l] - np.linalg.slogdet(H)[1]) / abs(ld[l]))
        tau = np.einsum("ij,ji->i", Ad.T, np.linalg.solve(H, Ad))
        worst = max(worst, relerr(lsc[:, l], 1 - w[:, l] * tau))
    check(worst < 1e-10, "%s k=%d: dense numpy comparison, relative error %.2e" % (tag, lib.simd_length, worst))
    rows.append((tag, lib.simd_length, "dense numpy (well-conditioned)", worst))
    s.close()


def test_sketch(lib, tag):
    A = sp.random(15, 40, density=0.25, random_state=8, format="csc") + sp.hstack([sp.identity(15), sp.csc_matrix((15, 25))])
    A = sp.csc_matrix(A)
    nl = lib.lanes
    w = np.full((40, nl), 1.0)
    out = []
    for _ in range(2):
        s = lib.solver(A, 77)
        s.decompose(w)
        out.append(s.leverage_score_complement(30))
        exact = s.leverage_score_complement(0)
        s.close()
    check(np.array_equal(out[0], out[1]), "%s k=%d: the sketched leverage score differs between two solvers with the same seed" % (tag, lib.simd_length))
    dev = float(np.mean(np.abs(out[0] - exact)))
    check(np.all(np.isfinite(out[0])) and dev < 0.5, "%s k=%d: sketched leverage score deviates by %.3f from the exact one" % (tag, lib.simd_length, dev))
    rows.append((tag, lib.simd_length, "sketch size 30: mean |sketch - exact|", dev))


def test_errors(lib, tag):
    A = sp.identity(3, format="csc")
    nl = lib.lanes
    s = lib.solver(A, 0)
    try:
        s.solve(np.zeros(3 * nl))
        check(False, "%s k=%d: solve before decompose did not fail" % (tag, lib.simd_length))
    except ps.PolytopeSolverError as e:
        check(e.code == 2 and "decompose" in e.message, "%s k=%d: solve before decompose gave code %d, %r" % (tag, lib.simd_length, e.code, e.message))
    for fn in (s.logdet, s.diag_l, lambda: s.leverage_score_complement(0), lambda: s.get_l(0)):
        try:
            fn()
            check(False, "%s k=%d: a command before decompose did not fail" % (tag, lib.simd_length))
        except ps.PolytopeSolverError as e:
            check(e.code == 2, "%s k=%d: command before decompose gave code %d" % (tag, lib.simd_length, e.code))
    try:
        s.get_l(nl)
        check(False, "%s k=%d: lane out of range accepted" % (tag, lib.simd_length))
    except ps.PolytopeSolverError as e:
        check(e.code in (1, 2), "%s k=%d: bad lane gave code %d" % (tag, lib.simd_length, e.code))
    s.close()
    # malformed matrices: row index outside the matrix, unsorted rows, decreasing column pointers
    import ctypes
    bad = [("row index out of range", [0, 1, 2], [0, 5], [1.0, 1.0], 3, 2),
           ("unsorted row indices", [0, 2], [1, 0], [1.0, 1.0], 3, 1),
           ("decreasing column pointers", [0, 2, 1], [0, 1], [1.0, 1.0], 3, 2)]
    for label, ptr, idx, val, m, n in bad:
        p = (ctypes.c_int64 * len(ptr))(*ptr)
        i = (ctypes.c_int64 * len(idx))(*idx)
        x = (ctypes.c_double * len(val))(*val)
        h = ctypes.c_void_p()
        msg = ctypes.create_string_buffer(256)
        rc = lib.dll.polytope_solver_new(ctypes.c_int64(m), ctypes.c_int64(n), p, i, x, ctypes.c_uint64(0), ctypes.byref(h), msg, 256)
        check(rc == 1 and not h.value and msg.value, "%s k=%d: %s gave code %d, message %r" % (tag, lib.simd_length, label, rc, msg.value))
    # a short message buffer is truncated and zero-terminated
    p = (ctypes.c_int64 * 2)(0, 1)
    i = (ctypes.c_int64 * 1)(9)
    x = (ctypes.c_double * 1)(1.0)
    h = ctypes.c_void_p()
    msg = ctypes.create_string_buffer(b"X" * 8, 8)
    rc = lib.dll.polytope_solver_new(ctypes.c_int64(3), ctypes.c_int64(1), p, i, x, ctypes.c_uint64(0), ctypes.byref(h), msg, 8)
    check(rc == 1 and len(msg.value) == 7, "%s k=%d: short message buffer gave %r" % (tag, lib.simd_length, msg.raw))
    # NULL message buffer and NULL handle
    rc = lib.dll.polytope_solver_new(ctypes.c_int64(3), ctypes.c_int64(1), p, i, x, ctypes.c_uint64(0), ctypes.byref(h), None, 0)
    check(rc == 1, "%s k=%d: NULL message buffer gave code %d" % (tag, lib.simd_length, rc))
    lib.dll.polytope_solver_delete(None)
    rc = lib.dll.polytope_solver_set_accuracy_target(None, ctypes.c_double(1.0), None, 0)
    check(rc == 1, "%s k=%d: NULL handle gave code %d" % (tag, lib.simd_length, rc))
    rows.append((tag, lib.simd_length, "error codes and messages", 0.0))


def test_lifetime(lib, tag):
    A = sp.random(10, 25, density=0.3, random_state=2, format="csc") + sp.hstack([sp.identity(10), sp.csc_matrix((10, 15))])
    nl = lib.lanes
    w = np.ones((25, nl))
    for _ in range(300):
        s = lib.solver(sp.csc_matrix(A), 1)
        s.decompose(w)
        s.close()
    # an unaligned input array (offset by one double) must give the same result as an aligned one
    base = np.ones(25 * nl + 1)
    s = lib.solver(sp.csc_matrix(A), 1)
    s.decompose(np.ascontiguousarray(w).reshape(-1))
    a = s.logdet()
    import ctypes
    acc = np.zeros(nl)
    err = ctypes.create_string_buffer(256)
    rc = lib.dll.polytope_solver_decompose(s.handle, base[1:].ctypes.data_as(ps._P_DBL), acc.ctypes.data_as(ps._P_DBL), err, 256)
    check(rc == 0 and np.array_equal(a, s.logdet()), "%s k=%d: an unaligned input array gives another result (code %d)" % (tag, lib.simd_length, rc))
    s.close()
    rows.append((tag, lib.simd_length, "300 create/delete cycles, unaligned input", 0.0))


def test_threads(lib, tag, ref):
    """OpenMP build: thread commands and bitwise equal results for 1 and 4 threads."""
    nl = lib.lanes
    A = sp.csc_matrix(ref["v4_c3_A"])
    w = to_lanes(ref["v4_c3_w_1"], 4)
    b = to_lanes(ref["v4_c3_b_1"], 4)
    res = {}
    for t in (1, 4):
        s = lib.solver(A, SEED)
        s.set_accuracy_target(0.0)
        s.set_threads(t)
        got = s.get_threads()
        want = min(t, nl) if lib.has_openmp else 1
        check(got == want, "%s k=%d: get_threads %d after set_threads(%d), expected %d" % (tag, lib.simd_length, got, t, want))
        s.decompose(w)
        res[t] = (s.solve(b).copy(), s.leverage_score_complement(0).copy(), s.logdet().copy())
        s.set_threads(0)
        check(s.get_threads() == 1, "%s: set_threads(0) gave %d threads" % (tag, s.get_threads()))
        s.close()
    same = all(np.array_equal(a, b) for a, b in zip(res[1], res[4]))
    check(same, "%s k=%d: results differ between 1 and 4 threads" % (tag, lib.simd_length))
    rows.append((tag, lib.simd_length, "1 and 4 threads give identical bits", 0.0 if same else 1.0))


def main():
    here = Path(__file__).resolve().parent
    ap = argparse.ArgumentParser()
    ap.add_argument("--lib-dir", required=True, help="folder with the libpolytopesolver files")
    ap.add_argument("--reference", default=str(here / "reference.mat"))
    ap.add_argument("--openmp", action="store_true", help="the bundle is the OpenMP build: expect OpenMP and test the threads")
    ap.add_argument("--json", default=None, help="write the error table to this file")
    args = ap.parse_args()
    libdir = Path(args.lib_dir)
    ref = scipy.io.loadmat(args.reference, squeeze_me=False)
    print("reference: MATLAB %s, mex file with %s instructions" % (np.ravel(ref["matlab"])[0], "AVX2" if float(np.ravel(ref["useAvx"])[0]) else "SSE"))

    # the SSE files run on every x86_64 processor; on Apple silicon there is one set of files
    sse0 = libdir / ps.shared_library_name(0, sse=True)
    if sse0.exists():
        avx_ok = ps.Library(str(sse0)).supports_avx2()
        features = ps.Library(str(sse0)).cpu_features()
        print("processor features:", ", ".join(k for k, v in features.items() if v))
        variants = [("SSE", True)] + ([("AVX2", False)] if avx_ok else [])
        if not avx_ok:
            print("this processor cannot run the AVX2 files; they are not tested")
    else:
        variants = [("plain", False)]
        print("no SSE files: Apple silicon bundle")

    per_quantity = {}
    t0 = time.time()
    for tag, sse in variants:
        for k in (0, 1, 4):
            path = libdir / ps.shared_library_name(k, sse=sse)
            lib = ps.Library(str(path))
            check(lib.simd_length == k, "%s: simd_length %d, expected %d" % (path.name, lib.simd_length, k))
            check(lib.lanes == max(k, 1), "%s: lanes %d" % (path.name, lib.lanes))
            check(lib.has_openmp == args.openmp, "%s: has_openmp %s, expected %s" % (path.name, lib.has_openmp, args.openmp))
            print("%s: simd_length %d, lanes %d, openmp %s" % (path.name, lib.simd_length, lib.lanes, lib.has_openmp), flush=True)
            test_against_mex(lib, ref, tag, per_quantity)
            test_negative_control(lib, tag, ref, rows)
            test_dense(lib, tag)
            test_sketch(lib, tag)
            test_errors(lib, tag)
            test_lifetime(lib, tag)
            if k == 4 and args.openmp:
                test_threads(lib, tag, ref)

    print("\nworst relative error against the mex solver (max-norm; logdet scalar)")
    print("%-12s %-8s %-8s %8s %12s" % ("lanes", "quantity", "limit", "n", "worst"))
    table = []
    for (kind, q), vals in sorted(per_quantity.items()):
        errs = [v[0] for v in vals]
        lim = max(v[1] for v in vals)
        print("%-12s %-8s %-8.0e %8d %12.2e" % (kind, q, lim, len(errs), max(errs)))
        table.append({"lanes": kind, "quantity": q, "limit": lim, "n": len(errs), "worst": max(errs)})
    print("\nother checks")
    for tag, k, what, val in rows:
        print("%-6s k=%d %-48s %.3e" % (tag, k, what, val))
    print("\n%.1f s, %d failure(s)" % (time.time() - t0, len(failures)))
    if args.json:
        Path(args.json).write_text(json.dumps({"against_mex": table, "failures": failures}, indent=1) + "\n")
    for f in failures:
        print("FAILED: " + f)
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
