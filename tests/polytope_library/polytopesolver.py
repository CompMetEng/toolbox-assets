"""ctypes binding of the C interface of the PolytopeSampler solver (polytope_solver_c.h).

Vectors with one value per lane are numpy arrays of shape (length, lanes) in C order, that is
the lane is the fastest index, as in the k-by-length arrays of the mex solver. Input arrays
may have any shape with length * lanes values; the lanes are the fastest index of the flattened array.
A solver with SIMD length 0 or 1 has one lane.
"""
import ctypes
import os
import sys

import numpy as np
import scipy.sparse as sp

_I64 = ctypes.c_int64
_P_I64 = ctypes.POINTER(ctypes.c_int64)
_P_DBL = ctypes.POINTER(ctypes.c_double)
_ERR_LEN = 512
# functions that return an error code but take no message buffer
_NO_MESSAGE = ("dims", "get_decompose_count", "set_threads", "get_threads")

CPU_FEATURES = ("SSE", "SSE2", "SSE3", "SSE41", "SSE42", "AVX", "AVX2", "FMA", "AVX512F", "OS_AVX", "OS_AVX512")


class PolytopeSolverError(RuntimeError):
    def __init__(self, code, message):
        super().__init__("%s (code %d)" % (message, code))
        self.code = code
        self.message = message


def shared_library_name(lanes, sse=False):
    ext = {"linux": "so", "darwin": "dylib", "win32": "dll"}["linux" if sys.platform.startswith("linux") else sys.platform]
    return "libpolytopesolver%d%s.%s" % (lanes, "SSE" if sse else "", ext)


class Library:
    """One loaded library file (one lane count and instruction set)."""

    def __init__(self, path):
        path = os.path.abspath(path)
        if sys.platform == "win32" and hasattr(os, "add_dll_directory"):
            os.add_dll_directory(os.path.dirname(path))
        self.path = path
        self.dll = ctypes.CDLL(path)
        d = self.dll
        d.polytope_solver_abi_version.restype = ctypes.c_int
        d.polytope_cpu_features.restype = ctypes.c_uint32
        d.polytope_cpu_supports_avx2.restype = ctypes.c_int
        d.polytope_solver_info.argtypes = [ctypes.POINTER(ctypes.c_int)] * 3
        err = [ctypes.c_char_p, ctypes.c_size_t]
        d.polytope_solver_new.argtypes = [_I64, _I64, _P_I64, _P_I64, _P_DBL, ctypes.c_uint64,
                                          ctypes.POINTER(ctypes.c_void_p)] + err
        d.polytope_solver_delete.argtypes = [ctypes.c_void_p]
        d.polytope_solver_delete.restype = None
        d.polytope_solver_dims.argtypes = [ctypes.c_void_p, _P_I64, _P_I64]
        d.polytope_solver_set_accuracy_target.argtypes = [ctypes.c_void_p, ctypes.c_double] + err
        d.polytope_solver_decompose.argtypes = [ctypes.c_void_p, _P_DBL, _P_DBL] + err
        d.polytope_solver_solve.argtypes = [ctypes.c_void_p, _P_DBL, _P_DBL] + err
        d.polytope_solver_leverage_score_complement.argtypes = [ctypes.c_void_p, _I64, _P_DBL] + err
        d.polytope_solver_logdet.argtypes = [ctypes.c_void_p, _P_DBL] + err
        d.polytope_solver_diag_l.argtypes = [ctypes.c_void_p, _P_DBL] + err
        d.polytope_solver_l_nnz.argtypes = [ctypes.c_void_p, _P_I64] + err
        d.polytope_solver_get_l.argtypes = [ctypes.c_void_p, _I64, _P_I64, _P_I64, _P_DBL] + err
        d.polytope_solver_get_decompose_count.argtypes = [ctypes.c_void_p, _P_I64]
        d.polytope_solver_set_threads.argtypes = [ctypes.c_void_p, ctypes.c_int]
        d.polytope_solver_get_threads.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.c_int)]
        if d.polytope_solver_abi_version() != 1:
            raise RuntimeError("%s has interface version %d, expected 1" % (path, d.polytope_solver_abi_version()))
        simd, lanes, omp = ctypes.c_int(), ctypes.c_int(), ctypes.c_int()
        d.polytope_solver_info(ctypes.byref(simd), ctypes.byref(lanes), ctypes.byref(omp))
        self.simd_length, self.lanes, self.has_openmp = simd.value, lanes.value, bool(omp.value)

    def cpu_features(self):
        bits = self.dll.polytope_cpu_features()
        return {name: bool(bits & (1 << i)) for i, name in enumerate(CPU_FEATURES)}

    def supports_avx2(self):
        return bool(self.dll.polytope_cpu_supports_avx2())

    def solver(self, A, seed=0):
        return Solver(self, A, seed)


def _dptr(a):
    return a.ctypes.data_as(_P_DBL)


class Solver:
    def __init__(self, lib, A, seed=0):
        self.lib = lib
        self.handle = ctypes.c_void_p()
        A = sp.csc_matrix(A, dtype=np.float64)
        A.sum_duplicates()
        A.sort_indices()
        self.m, self.n = A.shape
        self._p = np.ascontiguousarray(A.indptr, dtype=np.int64)
        self._i = np.ascontiguousarray(A.indices, dtype=np.int64)
        self._x = np.ascontiguousarray(A.data, dtype=np.float64)
        self._call("new", _I64(self.m), _I64(self.n), self._p.ctypes.data_as(_P_I64), self._i.ctypes.data_as(_P_I64),
                   _dptr(self._x), ctypes.c_uint64(seed), ctypes.byref(self.handle))

    @property
    def lanes(self):
        return self.lib.lanes

    def _call(self, name, *args):
        func = getattr(self.lib.dll, "polytope_solver_" + name)
        if name in _NO_MESSAGE:
            rc = func(*args)
            if rc != 0:
                raise PolytopeSolverError(rc, name + " failed")
            return
        err = ctypes.create_string_buffer(_ERR_LEN)
        rc = func(*args, err, _ERR_LEN)
        if rc != 0:
            raise PolytopeSolverError(rc, err.value.decode(errors="replace"))

    def _shape(self, length):
        return (length, self.lanes)

    def _lane_array(self, a, length):
        a = np.ascontiguousarray(a, dtype=np.float64)
        if a.size != length * self.lanes:
            raise ValueError("expected %d values, got %d" % (length * self.lanes, a.size))
        return a

    def close(self):
        if self.handle:
            self.lib.dll.polytope_solver_delete(self.handle)
            self.handle = ctypes.c_void_p()

    __del__ = close

    def set_accuracy_target(self, target):
        self._call("set_accuracy_target", self.handle, ctypes.c_double(target))

    def decompose(self, w):
        w = self._lane_array(w, self.n)
        acc = np.zeros(self.lanes)
        self._call("decompose", self.handle, _dptr(w), _dptr(acc))
        return acc

    def solve(self, b):
        b = self._lane_array(b, self.m)
        out = np.zeros(self._shape(self.m))
        self._call("solve", self.handle, _dptr(b), _dptr(out))
        return out

    def leverage_score_complement(self, sketch_size=0):
        out = np.zeros(self._shape(self.n))
        self._call("leverage_score_complement", self.handle, _I64(sketch_size), _dptr(out))
        return out

    def logdet(self):
        out = np.zeros(self.lanes)
        self._call("logdet", self.handle, _dptr(out))
        return out

    def diag_l(self):
        out = np.zeros(self._shape(self.m))
        self._call("diag_l", self.handle, _dptr(out))
        return out

    def get_l(self, lane=0):
        nnz = _I64()
        self._call("l_nnz", self.handle, ctypes.byref(nnz))
        p = np.zeros(self.m + 1, dtype=np.int64)
        i = np.zeros(nnz.value, dtype=np.int64)
        x = np.zeros(nnz.value)
        self._call("get_l", self.handle, _I64(lane), p.ctypes.data_as(_P_I64), i.ctypes.data_as(_P_I64), _dptr(x))
        return sp.csc_matrix((x, i, p), shape=(self.m, self.m))

    def decompose_count(self):
        out = np.zeros(self.lanes + 1, dtype=np.int64)
        self._call("get_decompose_count", self.handle, out.ctypes.data_as(_P_I64))
        return out

    def set_threads(self, threads):
        self._call("set_threads", self.handle, ctypes.c_int(threads))

    def get_threads(self):
        t = ctypes.c_int()
        self._call("get_threads", self.handle, ctypes.byref(t))
        return t.value
