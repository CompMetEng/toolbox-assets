#!/bin/bash
# Builds the Linux x86_64 files of the libSBML MATLAB interface inside the manylinux_2_28 container
# (glibc 2.28), so that they load on every Linux that MATLAB supports and need no newer libstdc++
# than the one in the system. The MATLAB installation of the runner is mounted read-only for its
# headers and libraries; the files are loaded and tested afterwards by MATLAB on the runner.
#
# Environment: WORK (workspace with the repository in $WORK/assets, mounted), MATLAB_ROOT (mounted).
set -euo pipefail
cd "$WORK"
ML="$MATLAB_ROOT"
OUT="$WORK/out/prebuilt"
mkdir -p "$OUT"
/opt/python/cp312-cp312/bin/pip install -q cmake
export PATH=/opt/python/cp312-cp312/bin:$PATH
PREFIX="$WORK/prefix-libsbml"
bash "$WORK/assets/scripts/build_libsbml_libs.sh" "$WORK/assets" "$WORK/build-libsbml" "$PREFIX"
# shellcheck disable=SC1091
source "$PREFIX/libs.env"
S="$WORK/assets/third_party/libsbml/src/bindings/matlab"
for e in TranslateSBML OutputSBML; do
  g++ -std=c++17 -O2 -fPIC -pthread -DUSE_UTF8STRING -DMX_COMPAT_64 -DMATLAB_MEX_FILE -D_GNU_SOURCE \
    -I"$PREFIX/include" -I"$ML/extern/include" -shared \
    "$S/$e.cpp" "$S/ModelDetails.cpp" "$S/StructureFields.cpp" "$S/CommonFunctions.cpp" \
    "$S/Filenames.cpp" "$S/InputOutput.cpp" "$SBML_LIB" "$EXPAT_LIB" "$ZLIB_LIB" \
    -Wl,--version-script,"$ML/extern/lib/glnxa64/mexFunction.map" \
    -L"$ML/bin/glnxa64" -lmx -lmex -lut -ldl -lm -static-libstdc++ -static-libgcc -o "$OUT/$e.mexa64"
  strip --strip-unneeded "$OUT/$e.mexa64"
  f="$OUT/$e.mexa64"
  echo "== $f"; readelf -d "$f" | grep NEEDED
  g=$(objdump -T "$f" | grep -o -E 'GLIBC_[0-9.]+' | sort -Vu | tail -1 | sed 's/GLIBC_//')
  echo "highest glibc symbol version: $g"
  [ "$(printf '%s\n' 2.28 "$g" | sort -V | tail -1)" = 2.28 ] || { echo "needs glibc $g, newer than 2.28"; exit 1; }
  if objdump -T "$f" | grep -q -E 'GLIBCXX_|CXXABI_'; then echo "needs a shared libstdc++"; exit 1; fi
done
