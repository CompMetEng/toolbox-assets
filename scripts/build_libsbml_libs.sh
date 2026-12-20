#!/bin/bash
# Builds the static libraries that the libSBML MATLAB interface is linked with: zlib, Expat and
# libSBML (with the stable packages: comp, distrib, fbc, groups, layout, multi, qual, render,
# spatial), from the sources in third_party/. Used on every platform; on Linux inside the
# manylinux container (build_libsbml_manylinux.sh).
#
#   build_libsbml_libs.sh <repository root> <build folder> <install prefix> [extra CMake arguments]
#
# The extra arguments carry the platform settings (generator, architecture, deployment target).
# Install layout: <prefix>/include (zlib, Expat), <prefix>/lib, and for libSBML the headers in
# <prefix>/include/sbml and the library libsbml-static.
set -euo pipefail
ROOT="$1"; BUILD="$2"; PREFIX="$3"; shift 3
EXTRA=("$@")
JOBS=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)
CONFIG=Release
COMMON=(-DCMAKE_BUILD_TYPE=$CONFIG -DCMAKE_POSITION_INDEPENDENT_CODE=ON -DBUILD_SHARED_LIBS=OFF
        -DCMAKE_INSTALL_PREFIX="$PREFIX" "${EXTRA[@]}")
mkdir -p "$BUILD" "$PREFIX"

build() {  # name source-dir extra cmake arguments
  local name="$1" src="$2"; shift 2
  cmake -S "$src" -B "$BUILD/$name" "${COMMON[@]}" "$@"
  cmake --build "$BUILD/$name" --config $CONFIG --parallel "$JOBS"
  cmake --install "$BUILD/$name" --config $CONFIG
}

build zlib "$ROOT/third_party/zlib" -DZLIB_BUILD_EXAMPLES=OFF -DZLIB_BUILD_TESTING=OFF -DZLIB_BUILD_SHARED=OFF -DZLIB_BUILD_STATIC=ON
build expat "$ROOT/third_party/expat" -DEXPAT_BUILD_TOOLS=OFF -DEXPAT_BUILD_EXAMPLES=OFF -DEXPAT_BUILD_TESTS=OFF \
      -DEXPAT_BUILD_DOCS=OFF -DEXPAT_SHARED_LIBS=OFF

ls -R "$PREFIX"/lib* 2>/dev/null | head -30 || true
# the zlib and Expat static libraries have different names per platform; find them
find_lib() {
  for pat in "$@"; do
    f=$(find "$PREFIX/lib" "$PREFIX/lib64" -maxdepth 1 -name "$pat" 2>/dev/null | head -1)
    [ -n "$f" ] && { echo "$f"; return; }
  done
  echo "no library matching $* in $PREFIX" >&2; exit 1
}
ZLIB_LIB=$(find_lib libz.a libzs.lib zs.lib zlibstatic.lib zlibstatic*.lib libzlibstatic.a zlib.lib)
EXPAT_LIB=$(find_lib libexpat.a libexpatMD.lib libexpat.lib expat.lib libexpatd.a)

build libsbml "$ROOT/third_party/libsbml" -DLIBSBML_SKIP_SHARED_LIBRARY=ON -DWITH_STABLE_PACKAGES=ON \
      -DWITH_EXPAT=ON -DWITH_LIBXML=OFF -DWITH_ZLIB=ON -DWITH_BZIP2=OFF -DWITH_CHECK=OFF \
      -DWITH_SWIG=OFF -DWITH_MATLAB=OFF -DWITH_EXAMPLES=OFF -DWITH_DOXYGEN=OFF \
      -DEXPAT_INCLUDE_DIR="$PREFIX/include" -DEXPAT_LIBRARY="$EXPAT_LIB" \
      -DLIBZ_INCLUDE_DIR="$PREFIX/include" -DLIBZ_LIBRARY="$ZLIB_LIB" \
      -DZLIB_INCLUDE_DIR="$PREFIX/include" -DZLIB_LIBRARY="$ZLIB_LIB" \
      -DLIBSBML_DEPENDENCY_DIR="$PREFIX"
SBML_LIB=$(find_lib libsbml-static.a libsbml-static.lib sbml-static.lib libsbml.lib)
# on Windows the shell paths (/d/a/...) are written as D:/a/... so that mex reads them as files
if command -v cygpath >/dev/null 2>&1; then
  SBML_LIB=$(cygpath -m "$SBML_LIB"); ZLIB_LIB=$(cygpath -m "$ZLIB_LIB"); EXPAT_LIB=$(cygpath -m "$EXPAT_LIB")
fi
echo "libraries: $SBML_LIB $ZLIB_LIB $EXPAT_LIB"
echo "SBML_LIB=$SBML_LIB" > "$PREFIX/libs.env"
echo "ZLIB_LIB=$ZLIB_LIB" >> "$PREFIX/libs.env"
echo "EXPAT_LIB=$EXPAT_LIB" >> "$PREFIX/libs.env"
