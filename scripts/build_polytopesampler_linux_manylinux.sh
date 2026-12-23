#!/bin/bash
# Builds the Linux x86_64 files of the PolytopeSampler solver inside the manylinux_2_28 container
# (glibc 2.28), so that they load on every Linux that has glibc 2.28 or newer (RHEL 8, Ubuntu 20.04
# and later). The C++ runtime is linked statically, so that the files need no libstdc++ of the system.
#
#   mex      PackedChol{0,1,4}.mexa64 (AVX2 and FMA), PackedChol{0,1,4}SSE.mexa64 and cpuInfo.mexa64,
#            with the sources, defines and flags of scripts/build_polytopesampler.m plus the
#            compiler and linker flags that the MATLAB mex command passes to g++; the headers and
#            libraries of a MATLAB installation (MATLAB_ROOT) are the only external inputs
#   lib      libpolytopesolver{0,1,4}.so (AVX2 and FMA) and libpolytopesolver{0,1,4}SSE.so for Python,
#            with the sources and flags of scripts/build_polytope_library.py; the C sources of AMD and
#            METIS (solver/order) are compiled once with CC and linked into every file
#
# Both come as a serial and an OpenMP build. With OpenMP the libgomp of the compiler is linked
# statically when libgomp.a can be linked into a shared object; otherwise the files need the
# shared libgomp.so.1 of the system, which the script reports.
#
# Every file is then checked: it needs no glibc symbol newer than 2.28, no libstdc++ symbol
# version, and no shared library other than glibc, MATLAB's libmx and libmex, and libgomp when the
# fallback was used. The files are loaded and tested afterwards on the runner (build_polytopesampler.m
# and build_polytope_library.py with their prebuilt option).
#
# Output (OUT_DIR, default $WORK/out/prebuilt):
#   mex/{serial,openmp}/*.mexa64   lib/{serial,openmp}/*.so   mex/compiler.txt   lib/compiler.txt
#
# Environment:
#   WORK         workspace folder
#   SOURCE_DIR   folder made by prepare_polytope_source.py (default $WORK/source)
#   MATLAB_ROOT  MATLAB installation, mounted read-only (needed when WANT_MEX is true)
#   WANT_MEX     true (default) or false
#   WANT_LIB     true (default) or false
#   WANT_OPENMP  true (default) or false
#   STATIC_GOMP  auto (default: shared libgomp when the static one cannot be used) or require
#   GOMP_MAX     newest libgomp symbol version that a file with a shared libgomp may need (default 4.5)
#   CHECK_GLIBC  true (default) or false; false skips the glibc 2.28 test (outside the container)
#   JOBS         number of compilations at the same time (default: number of processors)
set -euo pipefail
WORK=${WORK:?WORK is not set}
SOURCE_DIR=${SOURCE_DIR:-$WORK/source}
OUT=${OUT_DIR:-$WORK/out/prebuilt}
WANT_MEX=${WANT_MEX:-true}
WANT_LIB=${WANT_LIB:-true}
WANT_OPENMP=${WANT_OPENMP:-true}
STATIC_GOMP=${STATIC_GOMP:-auto}
CHECK_GLIBC=${CHECK_GLIBC:-true}
JOBS=${JOBS:-$(nproc)}
CXX=${CXX:-g++}
CC=${CC:-gcc}
GLIBC_MAX=2.28
# the newest libgomp symbol version in GCC 8, the compiler of RHEL 8, when the shared libgomp is used
GOMP_MAX=${GOMP_MAX:-4.5}

S="$SOURCE_DIR/solver"
[ -f "$S/PackedChol.cpp" ] || { echo "no solver source in $S"; exit 1; }
if [ "$WANT_MEX" = true ]; then
  ML=${MATLAB_ROOT:?MATLAB_ROOT is not set}
  [ -f "$ML/extern/lib/glnxa64/mexFunction.map" ] || { echo "no MATLAB installation in $ML"; exit 1; }
fi

BUILD="$OUT/../build"
rm -rf "$OUT" "$BUILD"
mkdir -p "$OUT" "$BUILD"
COMPILER=$($CXX --version | head -1)
echo "compiler: $COMPILER"
echo "glibc of the build system: $(ldd --version | head -1)"

# the flags of build_polytopesampler.m and build_polytope_library.py on Linux
OPTIM=(-O2 -DNDEBUG -fno-predictive-commoning)
AVX=(-mavx2 -mfma)
QD=(util.cc bits.cc dd_real.cc dd_const.cc qd_real.cc qd_const.cc)
# the C++ runtime is linked statically; --as-needed drops libraries that nothing uses
STATIC_RT=(-static-libstdc++ -static-libgcc)

# OpenMP runtime: static libgomp when it links into a shared object
GOMP_LINK=(-fopenmp)
GOMP_MODE=shared
if [ "$WANT_OPENMP" = true ]; then
  probe="$BUILD/gomp-probe"; mkdir -p "$probe"
  printf '#include <omp.h>\nextern "C" int probe(void){int n=0;\n#pragma omp parallel reduction(+:n)\nn+=1;\nreturn n+omp_get_max_threads();}\n' > "$probe/p.cpp"
  if $CXX -fopenmp -fPIC -shared "${STATIC_RT[@]}" "$probe/p.cpp" -o "$probe/p.so" -Wl,-Bstatic -lgomp -Wl,-Bdynamic -lpthread -ldl 2> "$probe/err.txt" \
     && ! readelf -d "$probe/p.so" | grep -q 'NEEDED.*libgomp'; then
    GOMP_MODE=static
    GOMP_LINK=(-Wl,-Bstatic -lgomp -Wl,-Bdynamic -lpthread -ldl)
    echo "OpenMP: libgomp is linked statically"
  else
    cat "$probe/err.txt" || true
    if [ "$STATIC_GOMP" = require ]; then
      echo "OpenMP: libgomp.a cannot be linked into a shared object and STATIC_GOMP=require"; exit 1
    fi
    echo "OpenMP: libgomp.a cannot be linked into a shared object here; the OpenMP files are linked"
    echo "        against the shared libgomp.so.1 and need it on the system that loads them"
  fi
fi

CMDS="$BUILD/commands.txt"; : > "$CMDS"

# add_target KIND(mex|lib) OMP(0|1) LANES SUFFIX("" or SSE): queue the compile and link of one file
add_target() {
  local kind=$1 omp=$2 lanes=$3 suffix=$4 dirname ext base dest arch=() src flags=() link=() ompc=() obj
  if [ "$suffix" = "" ]; then arch=("${AVX[@]}"); fi
  [ "$omp" = 1 ] && { dirname=openmp; ompc=(-fopenmp); } || dirname=serial
  local objdir="$BUILD/$kind-$dirname-$lanes$suffix"; mkdir -p "$objdir"
  if [ "$kind" = mex ]; then
    dest="$OUT/mex/$dirname/PackedChol$lanes$suffix.mexa64"
    src=("$S/PackedChol.cpp")
    flags=(-fexceptions -fno-omit-frame-pointer -pthread -fwrapv -D_GNU_SOURCE -DMATLAB_MEX_FILE -DMATLAB_DEFAULT_RELEASE=R2018a -I"$ML/extern/include")
    link=(-Wl,--version-script,"$ML/extern/lib/glnxa64/mexFunction.map" -Wl,--no-undefined -Wl,-rpath-link,"$ML/bin/glnxa64"
          -L"$ML/bin/glnxa64" -Wl,--as-needed -lmx -lmex -lm)
  else
    dest="$OUT/lib/$dirname/libpolytopesolver$lanes$suffix.so"
    src=("$S/PackedCholC.cpp" "$S/PolytopeOrderC.cpp")
    flags=(-std=c++17)
    # the symbols of the static runtime and of libgomp stay inside the library
    link=(-Wl,--exclude-libs,ALL -Wl,--as-needed "$BUILD/PolytopeCpuC.o" "$BUILD"/order/*.o)
  fi
  for f in "${QD[@]}"; do src+=("$S/qd/$f"); done
  [ "$omp" = 1 ] && link+=("${GOMP_LINK[@]}")
  # the sources are compiled one by one into objects, then linked
  {
    printf 'mkdir -p %q "$(dirname %q)" && cd %q && ' "$objdir" "$dest" "$objdir"
    printf '%q ' $CXX -c -fPIC "${flags[@]}" -DSIMD_LEN="$lanes" -I"$S" "${OPTIM[@]}" "${arch[@]}" "${ompc[@]}" "${src[@]}"
    printf '&& '
    printf '%q ' $CXX -shared -fPIC "${STATIC_RT[@]}" -pthread
    printf './*.o '
    printf '%q ' "${link[@]}" -o "$dest"
    printf '\n'
  } >> "$CMDS"
}

# the feature detection of the libraries is compiled once, without AVX flags
if [ "$WANT_LIB" = true ]; then
  $CXX -c -std=c++17 -fPIC "${OPTIM[@]}" -I"$S" "$S/PolytopeCpuC.cpp" -o "$BUILD/PolytopeCpuC.o"
  # AMD and METIS: C sources, hidden symbols, no AVX flags and no OpenMP
  O="$S/order"; mkdir -p "$BUILD/order"
  ORDER_CMDS="$BUILD/order-commands.txt"; : > "$ORDER_CMDS"
  for f in "$O"/amd/*.c "$O"/metis/libmetis/*.c "$O"/metis/GKlib/*.c; do
    printf '%q ' $CC -c -std=gnu99 -fPIC -fvisibility=hidden -DLINUX -D_FILE_OFFSET_BITS=64 -D_GNU_SOURCE -w "${OPTIM[@]}" \
      -I"$O/amd" -I"$O/metis/include" -I"$O/metis/libmetis" -I"$O/metis/GKlib" -o "$BUILD/order/$(basename "$(dirname "$f")")_$(basename "$f" .c).o" "$f" >> "$ORDER_CMDS"
    printf '\n' >> "$ORDER_CMDS"
  done
  xargs -d '\n' -n 1 -P "$JOBS" bash -c 'set -e; eval "$1"' _ < "$ORDER_CMDS"
fi

kinds=(0); [ "$WANT_OPENMP" = true ] && kinds=(0 1)
for omp in "${kinds[@]}"; do
  for lanes in 0 1 4; do
    for suffix in "" SSE; do
      [ "$WANT_MEX" = true ] && add_target mex "$omp" "$lanes" "$suffix"
      [ "$WANT_LIB" = true ] && add_target lib "$omp" "$lanes" "$suffix"
    done
  done
done

if [ "$WANT_MEX" = true ]; then
  # the feature detection of the mex bundles: the optimisation flags of mex, no AVX, no OpenMP
  for d in serial openmp; do
    [ "$d" = openmp ] && [ "$WANT_OPENMP" != true ] && continue
    mkdir -p "$OUT/mex/$d" "$BUILD/cpuinfo-$d"
    printf 'cd %q && %q -c -fPIC -fexceptions -fno-omit-frame-pointer -pthread -fwrapv -D_GNU_SOURCE -DMATLAB_MEX_FILE -DMATLAB_DEFAULT_RELEASE=R2018a -I%q %s %q && %q -shared -fPIC -static-libstdc++ -static-libgcc -pthread ./*.o -Wl,--version-script,%q -Wl,--no-undefined -Wl,-rpath-link,%q -L%q -Wl,--as-needed -lmx -lmex -lm -o %q\n' \
      "$BUILD/cpuinfo-$d" "$CXX" "$ML/extern/include" "${OPTIM[*]}" "$S/FeatureDetector/cpuInfo.cpp" "$CXX" \
      "$ML/extern/lib/glnxa64/mexFunction.map" "$ML/bin/glnxa64" "$ML/bin/glnxa64" "$OUT/mex/$d/cpuInfo.mexa64" >> "$CMDS"
  done
fi

echo "building $(wc -l < "$CMDS") files with $JOBS parallel jobs"
xargs -d '\n' -n 1 -P "$JOBS" bash -c 'set -e; eval "$1"' _ < "$CMDS"

for k in mex lib; do
  [ -d "$OUT/$k" ] || continue
  echo "$COMPILER, libstdc++ and libgcc linked statically, glibc $GLIBC_MAX container, OpenMP runtime $GOMP_MODE" > "$OUT/$k/compiler.txt"
done

# the files must not need a newer glibc than 2.28, any libstdc++ symbol version or any other library
# than glibc, MATLAB's libmx and libmex, and libgomp when the shared one is used
allowed='^(libc\.so\.6|libm\.so\.6|libpthread\.so\.0|libdl\.so\.2|librt\.so\.1|ld-linux-x86-64\.so\.2|libmx\.so|libmex\.so'
[ "$GOMP_MODE" = shared ] && allowed="$allowed|libgomp\.so\.1"
allowed="$allowed)\$"
status=0
n=0
while IFS= read -r f; do
  n=$((n + 1))
  echo "== $f"
  needed=$(readelf -d "$f" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p')
  echo "needed: $(echo $needed)"
  for lib in $needed; do
    echo "$lib" | grep -q -E "$allowed" || { echo "needs the library $lib"; status=1; }
  done
  g=$(objdump -T "$f" | grep -o -E 'GLIBC_[0-9.]+' | sort -Vu | tail -1 | sed 's/GLIBC_//' || true)
  echo "highest glibc symbol version: ${g:-none}"
  if [ "$CHECK_GLIBC" = true ] && [ -n "$g" ] && [ "$(printf '%s\n' "$GLIBC_MAX" "$g" | sort -V | tail -1)" != "$GLIBC_MAX" ]; then
    echo "needs glibc $g, newer than $GLIBC_MAX"; status=1
  fi
  if objdump -T "$f" | grep -q -E 'GLIBCXX_|CXXABI_'; then echo "needs a shared libstdc++"; status=1; fi
  gomp=$(objdump -T "$f" | grep -o -E 'GOMP_[0-9.]+' | sort -Vu | tail -1 | sed 's/GOMP_//' || true)
  if [ -n "$gomp" ]; then
    echo "highest libgomp symbol version: $gomp"
    if [ "$(printf '%s\n' "$GOMP_MAX" "$gomp" | sort -V | tail -1)" != "$GOMP_MAX" ]; then
      echo "needs libgomp GOMP_$gomp, newer than GOMP_$GOMP_MAX (the libgomp of GCC 8, RHEL 8)"; status=1
    fi
  fi
done < <(find "$OUT" -type f \( -name '*.mexa64' -o -name '*.so' \) | sort)
echo "checked $n files"
[ "$n" -gt 0 ] || { echo "no file was built"; exit 1; }
exit $status
