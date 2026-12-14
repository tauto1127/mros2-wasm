#!/bin/bash
# Prepare the native (Linux, host compiler) inputs of occupancy_grid_node that
# the WASI build takes from third_party/ and cmake_build/zlib-wasi/:
#   - zlib: built natively from the same source as the WASI libz.a
#   - Boost.Iostreams gzip/zlib: built natively with -fno-exceptions -fno-rtti
#     against the same Boost 1.74 headers (the WASI "noexcept" variant)
#   - Cairo: headers of the distribution's libcairo2-dev, extracted locally
#     (no system install); the program links the installed libcairo.so.2
# Outputs go to ${NATIVE_DEPS_DIR} (default cmake_build/native-deps).
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
CARTOGRAPHER_LIBRARY_ROOT=${CARTOGRAPHER_LIBRARY_ROOT:-${SCRIPT_DIR}/third_party/cartographer-library}
NATIVE_DEPS_DIR=${NATIVE_DEPS_DIR:-${SCRIPT_DIR}/cmake_build/native-deps}
BOOST_IOSTREAMS_TAG=boost-1.74.0
CXX=${CXX:-g++}

ZLIB_SOURCE_DIR=$(cd "${CARTOGRAPHER_LIBRARY_ROOT}/wasi/zlib" && pwd)
BOOST_HEADERS=$(cd "${CARTOGRAPHER_LIBRARY_ROOT}/wasi/boost-headers" && pwd)
mkdir -p "${NATIVE_DEPS_DIR}"

# zlib, configured like build_wasi_cartographer_deps.bash (no build type, so no
# optimization flags: the WASI libz.a has none either).
cmake -S "${ZLIB_SOURCE_DIR}" -B "${NATIVE_DEPS_DIR}/zlib-build" \
  -DCMAKE_BUILD_TYPE= -DBUILD_SHARED_LIBS=OFF
cmake --build "${NATIVE_DEPS_DIR}/zlib-build" --target zlibstatic --parallel 4
ZLIB_A=$(find "${NATIVE_DEPS_DIR}/zlib-build" -maxdepth 1 -name 'libz*.a' | head -n 1)
[ -n "${ZLIB_A}" ] || { echo "zlib build produced no static library" >&2; exit 1; }
cp "${ZLIB_A}" "${NATIVE_DEPS_DIR}/libz.a"

# Boost headers: the curated WASI set carries only the clang/libc++ config.
# Copy it and add the GCC, libstdc++ and Linux config headers of the same
# release, so g++ on Linux sees the same Boost 1.74.
BOOST_NATIVE_HEADERS=${NATIVE_DEPS_DIR}/boost-headers
rm -rf "${BOOST_NATIVE_HEADERS}"
cp -a "${BOOST_HEADERS}" "${BOOST_NATIVE_HEADERS}"
for f in compiler/gcc.hpp stdlib/libstdcpp3.hpp platform/linux.hpp detail/posix_features.hpp; do
  mkdir -p "$(dirname "${BOOST_NATIVE_HEADERS}/boost/config/${f}")"
  wget -q -O "${BOOST_NATIVE_HEADERS}/boost/config/${f}" \
    "https://raw.githubusercontent.com/boostorg/config/${BOOST_IOSTREAMS_TAG}/include/boost/config/${f}"
done

# Boost.Iostreams: only gzip.cpp and zlib.cpp are needed (FastGunzipString).
BOOST_SRC=${NATIVE_DEPS_DIR}/boost-iostreams-src
mkdir -p "${BOOST_SRC}" "${NATIVE_DEPS_DIR}/boost-iostreams-build"
for f in gzip.cpp zlib.cpp; do
  if [ ! -s "${BOOST_SRC}/${f}" ]; then
    wget -q -O "${BOOST_SRC}/${f}" \
      "https://raw.githubusercontent.com/boostorg/iostreams/${BOOST_IOSTREAMS_TAG}/src/${f}"
  fi
  "${CXX}" -c -fno-exceptions -fno-rtti \
    -I"${BOOST_NATIVE_HEADERS}" -I"${ZLIB_SOURCE_DIR}" \
    -o "${NATIVE_DEPS_DIR}/boost-iostreams-build/${f%.cpp}.o" "${BOOST_SRC}/${f}"
done
rm -f "${NATIVE_DEPS_DIR}/libboost_iostreams-noexcept.a"
ar rcs "${NATIVE_DEPS_DIR}/libboost_iostreams-noexcept.a" \
  "${NATIVE_DEPS_DIR}/boost-iostreams-build/gzip.o" \
  "${NATIVE_DEPS_DIR}/boost-iostreams-build/zlib.o"

# Cairo headers from the distribution package, matching the installed runtime.
CAIRO_VERSION=$(dpkg-query -W -f='${Version}' libcairo2)
CAIRO_ROOT=${NATIVE_DEPS_DIR}/cairo-dev
if [ ! -f "${CAIRO_ROOT}/usr/include/cairo/cairo.h" ]; then
  mkdir -p "${CAIRO_ROOT}"
  (cd "${NATIVE_DEPS_DIR}" && apt-get download "libcairo2-dev=${CAIRO_VERSION}")
  dpkg -x "${NATIVE_DEPS_DIR}"/libcairo2-dev_*.deb "${CAIRO_ROOT}"
fi
MULTIARCH=$(gcc -print-multiarch)
CAIRO_SO=/usr/lib/${MULTIARCH}/libcairo.so.2
[ -e "${CAIRO_SO}" ] || { echo "missing ${CAIRO_SO} (libcairo2)" >&2; exit 1; }

cat > "${NATIVE_DEPS_DIR}/native-deps.cmake" <<EOF
set(ZLIB_LIBRARY "${NATIVE_DEPS_DIR}/libz.a" CACHE FILEPATH "" FORCE)
set(NATIVE_BOOST_INCLUDE_DIR "${BOOST_NATIVE_HEADERS}" CACHE PATH "" FORCE)
set(NATIVE_BOOST_IOSTREAMS_LIBRARY "${NATIVE_DEPS_DIR}/libboost_iostreams-noexcept.a" CACHE FILEPATH "" FORCE)
set(NATIVE_CAIRO_INCLUDE_DIR "${CAIRO_ROOT}/usr/include" CACHE PATH "" FORCE)
set(NATIVE_CAIRO_LIBRARY "${CAIRO_SO}" CACHE FILEPATH "" FORCE)
EOF
echo "native deps: ${NATIVE_DEPS_DIR}/native-deps.cmake (cairo ${CAIRO_VERSION})"
