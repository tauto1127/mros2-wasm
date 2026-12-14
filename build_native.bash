#!/bin/bash
# Build an mROS 2 app as a native Linux executable with the host compiler
# (x86_64 or aarch64), from the same cmsis-wasm / lwip-wasm / mros2 sources as
# the WASI guest. Mirrors build.bash "all", without the wasi-sdk toolchain.
#   ./build_native.bash all <appname>     -> cmake_build/native-<appname>/<appname>
#   ./build_native.bash clean
# occupancy_grid_node needs build_native_deps.bash first (zlib, Boost.Iostreams,
# Cairo and pixman); its outputs are passed in through native-deps.cmake.
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
CARTOGRAPHER_ROOT=${CARTOGRAPHER_ROOT:-${SCRIPT_DIR}/third_party/cartographer}
CARTOGRAPHER_LIBRARY_ROOT=${CARTOGRAPHER_LIBRARY_ROOT:-${SCRIPT_DIR}/third_party/cartographer-library}
NATIVE_DEPS_DIR=${NATIVE_DEPS_DIR:-${SCRIPT_DIR}/cmake_build/native-deps}
JOBS=${JOBS:-4}

usage() { echo "Usage: $0 {all <appname>|clean}" >&2; exit 1; }
[ $# -ge 1 ] || usage
cd "${SCRIPT_DIR}"

if [ "$1" = clean ]; then
  # Keeps cmake_build/native-deps (build_native_deps.bash output).
  rm -rf cmsis-wasm/public lwip-wasm/public
  find cmake_build -maxdepth 1 -name 'native-*' ! -name native-deps -exec rm -rf {} +
  exit 0
fi
[ "$1" = all ] && [ $# -eq 2 ] || usage
APPNAME=$2
[ -d "workspace/${APPNAME}" ] || { echo "ERROR: can not find workspace/${APPNAME}" >&2; exit 1; }

download_files() {
  (cd "$1" && bash Third_Party/download.bash)
}

# cmsis-wasm and lwip-wasm install into their public/ directories, which the
# top-level project reads with find_package(). A WASI build installs there too,
# so never mix the two in one checkout without "clean" in between.
build_subdirectory() {
  local dir=$1
  cmake -S "${dir}" -B "cmake_build/native-sub-${dir}"
  cmake --build "cmake_build/native-sub-${dir}" --parallel "${JOBS}"
  cmake --install "cmake_build/native-sub-${dir}"
}

download_files cmsis-wasm
build_subdirectory cmsis-wasm
download_files lwip-wasm
# Same edit as build.bash: errno comes from libc, not from lwIP.
sed -i 's/^#define LWIP_PROVIDE_ERRNO/\/\* #define LWIP_PROVIDE_ERRNO \*\//g' \
  lwip-wasm/Third_Party/STM32CubeF7/Middlewares/Third_Party/LwIP/system/arch/cc.h
build_subdirectory lwip-wasm

(cd workspace && python3 ../mros2/mros2_header_generator/templates_generator.py "${APPNAME}")

EXTRA_ARGS=()
if [ -f "${NATIVE_DEPS_DIR}/native-deps.cmake" ]; then
  EXTRA_ARGS+=(-C "${NATIVE_DEPS_DIR}/native-deps.cmake")
fi
BUILD_DIR=cmake_build/native-${APPNAME}
cmake "${EXTRA_ARGS[@]}" -S . -B "${BUILD_DIR}" \
  -DCMAKE_APPNAME="${APPNAME}" \
  -DCARTOGRAPHER_ROOT="${CARTOGRAPHER_ROOT}" \
  -DCARTOGRAPHER_LIBRARY_ROOT="${CARTOGRAPHER_LIBRARY_ROOT}" \
  -DCMAKE_EXPORT_COMPILE_COMMANDS=1
cmake --build "${BUILD_DIR}" --target "MODULE_${APPNAME}" --parallel "${JOBS}"
echo "native executable: ${SCRIPT_DIR}/${BUILD_DIR}/${APPNAME}"
