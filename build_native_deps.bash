#!/bin/bash
# Prepare the native (Linux, host compiler) inputs of occupancy_grid_node that
# the WASI build takes from third_party/ and cmake_build/zlib-wasi/:
#   - zlib: built natively from the same source as the WASI libz.a
#   - Boost.Iostreams gzip/zlib: built natively with -fno-exceptions -fno-rtti
#     against the same Boost 1.74 headers (the WASI "noexcept" variant)
#   - Cairo and pixman: built natively as static libraries from the same
#     upstream development snapshots as the WASI libcairo.a (1.18.5) and
#     libpixman-1.a (0.46.5), with the same features and optimization levels
#     (see the Cairo section below)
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

# Cairo and pixman, matched to third_party/lib/libcairo.a and libpixman-1.a.
# Their build recipe was not kept; what the libraries themselves show:
#   - versions 1.18.5 and 0.46.5 are upstream development versions (between
#     the 1.18.4/1.18.6 and 0.46.4 releases); the WASI libraries were committed
#     on 2026-07-18, so the last upstream commits before that date are used
#   - Cairo: image, mime, observer, recording surfaces and user fonts only
#     (cairo-features.h), built with Meson's default buildtype=debug (-O0):
#     its archive keeps the same 117 objects and the static inline helpers as
#     local copies (18 copies of _cairo_fixed_from_int), like a native debug
#     build and unlike debugoptimized
#   - pixman: pixman's own default buildtype=debugoptimized (-O2), and no SIMD
#     objects (mmx/sse2/ssse3 off), giving the same 32 objects
CAIRO_COMMIT=bd04e43e201ef9beddcacdf379b610a0e199112e   # master, 2026-07-11
PIXMAN_COMMIT=14735ced17e0053abbb925f9cf18c05ed9f52378  # master, 2026-06-15
MESON_VERSION=1.12.1
NINJA_VERSION=1.13.2

if command -v meson >/dev/null && command -v ninja >/dev/null; then
  MESON=meson
else
  MESON_VENV=${NATIVE_DEPS_DIR}/meson-venv
  if [ ! -x "${MESON_VENV}/bin/meson" ]; then
    python3 -m venv "${MESON_VENV}"
    "${MESON_VENV}/bin/pip" install -q "meson==${MESON_VERSION}" "ninja==${NINJA_VERSION}"
  fi
  export PATH=${MESON_VENV}/bin:${PATH}
  MESON=meson
fi

# GitLab's archive of one commit (a shallow git fetch of cairo stalled). The
# archive is kept and resumed, because the download can be slow (cairo ~48 MB).
fetch_commit() { # project commit dir
  local stamp=$3/.commit
  local archive=${NATIVE_DEPS_DIR}/$(basename "$1")-$2.tar.gz
  if [ "$(cat "${stamp}" 2>/dev/null)" != "$2" ]; then
    until gzip -t "${archive}" 2>/dev/null; do
      curl -sfL --retry 5 -C - -o "${archive}.part" \
        "https://gitlab.freedesktop.org/$1/-/archive/$2/archive.tar.gz" || true
      if gzip -t "${archive}.part" 2>/dev/null; then
        mv "${archive}.part" "${archive}"
      else
        sleep 10
      fi
    done
    rm -rf "$3"
    mkdir -p "$3"
    tar xzf "${archive}" -C "$3" --strip-components=1
    echo "$2" > "${stamp}"
  fi
}

CAIRO_PREFIX=${NATIVE_DEPS_DIR}/cairo-prefix
fetch_commit pixman/pixman "${PIXMAN_COMMIT}" "${NATIVE_DEPS_DIR}/pixman-src"
fetch_commit cairo/cairo "${CAIRO_COMMIT}" "${NATIVE_DEPS_DIR}/cairo-src"

rm -rf "${NATIVE_DEPS_DIR}/pixman-build" "${NATIVE_DEPS_DIR}/cairo-build" "${CAIRO_PREFIX}"
"${MESON}" setup "${NATIVE_DEPS_DIR}/pixman-build" "${NATIVE_DEPS_DIR}/pixman-src" \
  --prefix="${CAIRO_PREFIX}" --libdir=lib --buildtype=debugoptimized \
  -Ddefault_library=static -Dmmx=disabled -Dsse2=disabled -Dssse3=disabled \
  -Dopenmp=disabled -Dgtk=disabled -Dlibpng=disabled -Dtests=disabled -Ddemos=disabled
"${MESON}" install -C "${NATIVE_DEPS_DIR}/pixman-build" --quiet

PKG_CONFIG_PATH=${CAIRO_PREFIX}/lib/pkgconfig \
"${MESON}" setup "${NATIVE_DEPS_DIR}/cairo-build" "${NATIVE_DEPS_DIR}/cairo-src" \
  --prefix="${CAIRO_PREFIX}" --libdir=lib --buildtype=debug \
  -Ddefault_library=static -Dpng=disabled -Dfreetype=disabled -Dfontconfig=disabled \
  -Dxlib=disabled -Dxcb=disabled -Dxlib-xcb=disabled -Dzlib=disabled -Dtee=disabled \
  -Dglib=disabled -Dspectre=disabled -Dlzo=disabled -Dtests=disabled \
  -Dgtk2-utils=disabled -Dsymbol-lookup=disabled -Ddwrite=disabled -Dquartz=disabled
"${MESON}" install -C "${NATIVE_DEPS_DIR}/cairo-build" --quiet

CAIRO_VERSION=$(sed -n 's/^#define CAIRO_VERSION_MICRO //p' "${CAIRO_PREFIX}/include/cairo/cairo-version.h")
[ "${CAIRO_VERSION}" = 5 ] || { echo "unexpected Cairo micro version ${CAIRO_VERSION}" >&2; exit 1; }

cat > "${NATIVE_DEPS_DIR}/native-deps.cmake" <<EOF
set(ZLIB_LIBRARY "${NATIVE_DEPS_DIR}/libz.a" CACHE FILEPATH "" FORCE)
set(NATIVE_BOOST_INCLUDE_DIR "${BOOST_NATIVE_HEADERS}" CACHE PATH "" FORCE)
set(NATIVE_BOOST_IOSTREAMS_LIBRARY "${NATIVE_DEPS_DIR}/libboost_iostreams-noexcept.a" CACHE FILEPATH "" FORCE)
set(NATIVE_CAIRO_INCLUDE_DIR "${CAIRO_PREFIX}/include" CACHE PATH "" FORCE)
set(NATIVE_CAIRO_LIBRARY "${CAIRO_PREFIX}/lib/libcairo.a" CACHE FILEPATH "" FORCE)
set(NATIVE_PIXMAN_LIBRARY "${CAIRO_PREFIX}/lib/libpixman-1.a" CACHE FILEPATH "" FORCE)
EOF
echo "native deps: ${NATIVE_DEPS_DIR}/native-deps.cmake (cairo 1.18.5 ${CAIRO_COMMIT:0:7}, pixman 0.46.5 ${PIXMAN_COMMIT:0:7})"
