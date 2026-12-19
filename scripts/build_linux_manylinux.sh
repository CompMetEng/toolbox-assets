#!/bin/bash
# Builds the Linux x86_64 libraries and MEX files inside the manylinux_2_28 container (glibc 2.28),
# so that the files load on every Linux that MATLAB supports and need no newer libstdc++ than the
# one in the system. The MATLAB installation of the runner is mounted read-only for its headers
# and libraries; the files are loaded and tested afterwards by MATLAB on the runner.
#
# Environment: WORK (workspace, mounted), MATLAB_ROOT (mounted), ML_REL (MATLAB release, for
# the SCIP interface), WANT_GLPK, WANT_SCIP (true or false), SCIP_VERSION.
set -euo pipefail
cd "$WORK"
ML="$MATLAB_ROOT"
OUT="$WORK/out/prebuilt"
mkdir -p "$OUT"
/opt/python/cp312-cp312/bin/pip install -q cmake
export PATH=/opt/python/cp312-cp312/bin:$PATH
JOBS=$(getconf _NPROCESSORS_ONLN)
# the C++ runtime is linked statically; MATLAB's own headers and libraries are the only shared inputs
MEXFLAGS=(-shared -fPIC -O2 -static-libstdc++ -static-libgcc -fexceptions -D_GNU_SOURCE -DMATLAB_MEX_FILE
          -DMATLAB_DEFAULT_RELEASE=R2017b -I"$ML/extern/include"
          -Wl,--version-script,"$ML/extern/lib/glnxa64/mexFunction.map" -L"$ML/bin/glnxa64")

if [ "$WANT_GLPK" = true ]; then
  PREFIX="$WORK/prefix-glpk"
  (cd src/glpk && ./configure --prefix="$PREFIX" --disable-shared --enable-static --with-pic --disable-dl --without-gmp --without-zlib CFLAGS="-O2 -fPIC" \
     && make -j"$JOBS" && make install)
  g++ "${MEXFLAGS[@]}" -I"$PREFIX/include" -I"$WORK/glpkmex" "$WORK/glpkmex/glpkcc.cpp" "$PREFIX/lib/libglpk.a" -lmx -lmex -o "$OUT/glpkcc.mexa64"
fi

if [ "$WANT_SCIP" = true ]; then
  PREFIX="$WORK/prefix-scip"
  cmake -S src/scip -B build-scip -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$PREFIX" -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
    -DSHARED=OFF -DBUILD_SHARED_LIBS=OFF -DSOPLEX=ON -DPAPILO=OFF -DZIMPL=OFF -DUG=OFF -DGCG=OFF -DBOOST=OFF \
    -DGMP=OFF -DREADLINE=OFF -DZLIB=OFF -DIPOPT=OFF -DTPI=none -DAMPL=OFF -DSYM=none -DLAPACK=OFF \
    -DBUILD_TESTING=OFF -DSCIP_BUILD_EXAMPLES=OFF
  cmake --build build-scip --parallel "$JOBS"
  cmake --install build-scip
  mkdir -p "$PREFIX/share"
  cp src/scip/scip/LICENSE "$PREFIX/share/LICENSE-SCIP.txt"
  cp src/scip/soplex/LICENSE "$PREFIX/share/LICENSE-SoPlex.txt"
  S="$WORK/scipif/Source/scip"
  LIBDIR="$PREFIX/lib"; [ -d "$LIBDIR" ] || LIBDIR="$PREFIX/lib64"
  g++ "${MEXFLAGS[@]}" -DML_VER="$ML_REL" -DOPTI_VER=3.00 -I"$PREFIX/include" -I"$S/Include" \
      "$S/scipmex.cpp" "$S/scipeventmex.cpp" "$S/scipnlmex.cpp" "$LIBDIR/libscip.a" "$LIBDIR/libsoplex.a" -lut -lmx -lmex -o "$OUT/scip.mexa64"
fi

# the files must not need a newer glibc than 2.28 or any libstdc++ symbol version
for f in "$OUT"/*.mexa64; do
  echo "== $f"; readelf -d "$f" | grep NEEDED
  g=$(objdump -T "$f" | grep -o -E 'GLIBC_[0-9.]+' | sort -Vu | tail -1 | sed 's/GLIBC_//')
  echo "highest glibc symbol version: $g"
  [ "$(printf '%s\n' 2.28 "$g" | sort -V | tail -1)" = 2.28 ] || { echo "needs glibc $g, newer than 2.28"; exit 1; }
  if objdump -T "$f" | grep -q -E 'GLIBCXX_|CXXABI_'; then echo "needs a shared libstdc++"; exit 1; fi
done
