set(APL_CMAKE_VERSION 3.5.1)
cmake_minimum_required(VERSION ${APL_CMAKE_VERSION})

# Set WASI-specific flags before project() call
if(CMAKE_TOOLCHAIN_FILE MATCHES "wasi-sdk")
	set(CMAKE_C_COMPILER_WORKS 1)
	set(CMAKE_CXX_COMPILER_WORKS 1)
	set(CMAKE_C_FLAGS_INIT "-Wno-unused-command-line-argument")
	set(CMAKE_CXX_FLAGS_INIT "-Wno-unused-command-line-argument")
endif()

if(NOT DEFINED CMAKE_APPNAME)
  set(CMAKE_APPNAME "echoback_string")
endif()

project(mros2-wasm-project
  VERSION 1.0.0
  LANGUAGES CXX C
)

# Keep project dependencies relative to this repository. CMake resolves these
# paths to absolute paths internally, while the checkout remains relocatable.
set(WAMR_ROOT "${PROJECT_SOURCE_DIR}/third_party/wamr" CACHE PATH
    "WAMR checkout containing core/iwasm/libraries/lib-socket")
set(CARTOGRAPHER_ROOT "${PROJECT_SOURCE_DIR}/third_party/cartographer" CACHE PATH
    "Cartographer source checkout")
set(CARTOGRAPHER_LIBRARY_ROOT
    "${PROJECT_SOURCE_DIR}/third_party/cartographer-library" CACHE PATH
    "Cartographer WASI dependency libraries")
set(ZLIB_LIBRARY
    "${PROJECT_SOURCE_DIR}/cmake_build/zlib-wasi/libz.a" CACHE FILEPATH
    "WASI-built static zlib library")

message(STATUS "WAMR_ROOT=${WAMR_ROOT}")
message(STATUS "CARTOGRAPHER_ROOT=${CARTOGRAPHER_ROOT}")
message(STATUS "CARTOGRAPHER_LIBRARY_ROOT=${CARTOGRAPHER_LIBRARY_ROOT}")
message(STATUS "ZLIB_LIBRARY=${ZLIB_LIBRARY}")

set(debug true)
# set(CMAKE_C_FLAGS "-std=gnu99")
set(CMAKE_C_FLAGS "${CMAKE_C_FLAGS} -g")
set(CMAKE_C_FLAGS "${CMAKE_C_FLAGS} -O0")
set(CMAKE_C_FLAGS  "${CMAKE_C_FLAGS} -Wall")
set(CMAKE_C_FLAGS  "${CMAKE_C_FLAGS} -Wunknown-pragmas")
set(CMAKE_C_FLAGS  "${CMAKE_C_FLAGS} -Wtrigraphs")
set(CMAKE_C_FLAGS  "${CMAKE_C_FLAGS} -Wimplicit-int")
set(CMAKE_CXX_FLAGS "${CMAKE_CXX_FLAGS} -g")
set(CMAKE_CXX_FLAGS "${CMAKE_CXX_FLAGS} -O0")

# The same sources build either a WASI guest (wasi-sdk toolchain) or a native
# Linux executable (host compiler).
if(CMAKE_TOOLCHAIN_FILE MATCHES "wasi-sdk")
  set(MROS2_TARGET_WASI TRUE)
else()
  set(MROS2_TARGET_WASI FALSE)
  find_package(Threads REQUIRED)
endif()

add_compile_definitions(OS_POSIX)
add_compile_definitions(osObjectsExternal)
add_compile_definitions(STM32F767xx)

message(STATUS "CMAKE_APPNAME=${CMAKE_APPNAME}")
set(MROS2_APPNAME ${CMAKE_APPNAME})

# CMSIS lib
add_subdirectory(cmsis-wasm)

set(cmsis_DIR "${PROJECT_SOURCE_DIR}/cmsis-wasm/public")
message(STATUS "cmsis_DIR=${cmsis_DIR}")
find_package(cmsis REQUIRED)

# LWIP lib
add_subdirectory(lwip-wasm)

set(lwip_DIR "${PROJECT_SOURCE_DIR}/lwip-wasm/public")
message(STATUS "lwip_DIR=${lwip_DIR}")
find_package(lwip REQUIRED)

# mros2 & embeddedRTPS lib
set(mros2_DIR "${PROJECT_SOURCE_DIR}/mros2")
message(STATUS "mros2_DIR=${mros2_DIR}")
add_library(mros2 INTERFACE)

set(CMAKE_OS_POSIX true)
add_subdirectory(mros2)

# Application combines (CMSIS LWIP EmbeddedRTPS mROS2)
include(workspace/${MROS2_APPNAME}/Filelists.cmake) 

function(COMPILE_TO_WASM SOURCE_FILE)
	# get_filename_component(FILE_NAME ${SOURCE_FILE} NAME_WLE)
  # 出力ファイル名をアプリ名にする
  set(FILE_NAME ${CMAKE_APPNAME})


	set(WASM_MODULE ${FILE_NAME}.wasm)

	set(MAIN_TARGET_NAME MODULE_${FILE_NAME})
	add_executable(${MAIN_TARGET_NAME} ${SOURCE_FILE} ${ARGN})
  	set_target_properties(${MAIN_TARGET_NAME} PROPERTIES OUTPUT_NAME ${WASM_MODULE})
    target_include_directories(${MAIN_TARGET_NAME}
      # CMSIS INCLUDES
      PRIVATE ${cmsis_DIR}/include

      # LWIP INCLUDES
      PRIVATE ${lwip_DIR}/include/posix
      PRIVATE ${lwip_DIR}/include/lwip
      PRIVATE ${lwip_DIR}/include/system

      # embeddedRTPS INCLUDES
      PRIVATE ${mros2_DIR}/include

      # mROS2 INCLUDES
      PRIVATE ${mros2_DIR}/include/mros2
      PRIVATE ${mros2_DIR}/include/mros2_msgs

      # rtps/config.h
      PRIVATE ${PROJECT_SOURCE_DIR}/include
      # app
      PRIVATE ${PROJECT_SOURCE_DIR}/workspace/${MROS2_APPNAME}
      PRIVATE ${PROJECT_SOURCE_DIR}/workspace/custom_msgs
    )
    if(apl_INCLUDES)
      target_include_directories(${MAIN_TARGET_NAME} PRIVATE ${apl_INCLUDES})
    endif()
    if(apl_SYSTEM_INCLUDES)
      target_include_directories(${MAIN_TARGET_NAME} SYSTEM PRIVATE ${apl_SYSTEM_INCLUDES})
    endif()

    if(apl_CXXFLAGS)
      target_compile_options(${MAIN_TARGET_NAME} PRIVATE ${apl_CXXFLAGS})
    endif()

    if(NOT MROS2_TARGET_WASI)
      # Native Linux: an ordinary ELF executable on glibc pthreads and BSD
      # sockets. No WAMR socket extension, no shared linear memory.
      set_target_properties(${MAIN_TARGET_NAME} PROPERTIES OUTPUT_NAME ${FILE_NAME})
      target_link_libraries(${MAIN_TARGET_NAME} PRIVATE mros2 lwip cmsis Threads::Threads)
      if(apl_LIBS)
        target_link_libraries(${MAIN_TARGET_NAME} PRIVATE ${apl_LIBS})
      endif()
      if(apl_LINK_LIBS)
        target_link_libraries(${MAIN_TARGET_NAME} PRIVATE ${apl_LINK_LIBS})
      endif()
      return()
    endif()

  	target_compile_options(${MAIN_TARGET_NAME} INTERFACE -pthread -nostdlib -z stack-size=65536)
  	target_link_libraries(${MAIN_TARGET_NAME} PRIVATE socket_wasi_ext mros2 lwip cmsis)
    if(apl_LIBS)
      target_link_libraries(${MAIN_TARGET_NAME} PRIVATE ${apl_LIBS})
    endif()
    if(apl_LINK_LIBS)
      target_link_libraries(${MAIN_TARGET_NAME} PRIVATE ${apl_LINK_LIBS})
    endif()

    target_link_options(${MAIN_TARGET_NAME} PRIVATE
        LINKER:--export=__heap_base,--export=__data_end
        LINKER:--export=__wasm_call_ctors
        LINKER:--shared-memory
        # LINKER:--import-memory
        # LINKER:--export-memory
        # 初期メモリは 64 MiB、最大は 512 MiB（必要な分だけ増える）。
        # 初期を 1 GiB にすると C/R で毎回 1 GiB を書き出す。
        # 最大を 1 GiB にすると chiwawa（共有メモリを最大の大きさで確保する）の既定の上限に収まらない
        LINKER:--initial-memory=67108864,--max-memory=536870912
        LINKER:-zstack-size=6553600

        LINKER:--no-check-features
        LINKER:--allow-undefined
        LINKER:--export=malloc,--export=free,--export=calloc,--export=realloc
	)
endfunction()

message(STATUS "apl_SRCS is : ${apl_SRCS}")
compile_to_wasm(${apl_SRCS})
