#!/bin/bash
# Builds the Linux x86_64 HiGHS library and the HiGHSMEX file inside the manylinux_2_28 container
# (glibc 2.28), so that the file loads on every Linux that MATLAB supports and needs no newer
# libstdc++ than the one in the system. The MATLAB installation of the runner is mounted read-only
# for its headers and libraries; the file is loaded and tested afterwards by MATLAB on the runner.
#
# Environment: WORK (workspace, mounted), MATLAB_ROOT (mounted).
set -euo pipefail
cd "$WORK"
ML="$MATLAB_ROOT"
OUT="$WORK/out/prebuilt"
mkdir -p "$OUT"
/opt/python/cp312-cp312/bin/pip install -q cmake
export PATH=/opt/python/cp312-cp312/bin:$PATH
JOBS=$(getconf _NPROCESSORS_ONLN)
PREFIX="$WORK/prefix-highs"
# no zlib; no HiPO or BLAS, which the interface does not need for LP and MILP
cmake -S src/highs -B build-highs -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$PREFIX" \
  -DBUILD_SHARED_LIBS=OFF -DZLIB=OFF -DCMAKE_POSITION_INDEPENDENT_CODE=ON -DBUILD_TESTING=OFF
cmake --build build-highs --parallel "$JOBS"
cmake --install build-highs
LIBDIR="$PREFIX/lib"; [ -d "$LIBDIR" ] || LIBDIR="$PREFIX/lib64"
# the C++ MEX API headers need C++17 or later. The libraries of the C++ MEX API come from MATLAB
g++ -std=c++20 -O2 -fPIC -pthread -DMX_COMPAT_64 -DMATLAB_MEX_FILE -DMATLAB_MEXCMD_RELEASE=R2018a -D_GNU_SOURCE \
  -I"$PREFIX/include/highs" -I"$ML/extern/include" -c "$WORK/hmex/highsmex.cpp" -o "$WORK/highsmex.o"
g++ -shared -pthread -Wl,--no-undefined -Wl,--version-script,"$ML/extern/lib/glnxa64/mexFunction.map" \
  "$WORK/highsmex.o" "$LIBDIR/libhighs.a" -L"$ML/bin/glnxa64" -L"$ML/extern/bin/glnxa64" \
  -lMatlabDataArray -lmx -lmex -ldl -lm -static-libstdc++ -static-libgcc -o "$OUT/highsmex.mexa64"

# the file must not need a newer glibc than 2.28 or any libstdc++ symbol version
f="$OUT/highsmex.mexa64"
echo "== $f"; readelf -d "$f" | grep NEEDED
g=$(objdump -T "$f" | grep -o -E 'GLIBC_[0-9.]+' | sort -Vu | tail -1 | sed 's/GLIBC_//')
echo "highest glibc symbol version: $g"
[ "$(printf '%s\n' 2.28 "$g" | sort -V | tail -1)" = 2.28 ] || { echo "needs glibc $g, newer than 2.28"; exit 1; }
if objdump -T "$f" | grep -q -E 'GLIBCXX_|CXXABI_'; then echo "needs a shared libstdc++"; exit 1; fi
