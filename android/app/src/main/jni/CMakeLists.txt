# DevFriend Network Lab native build (Gradle externalNativeBuild -> CMake).
#
# Builds libhev-socks5-tunnel.so from the pinned, unmodified source tree in ./hev-socks5-tunnel
# (heiher/hev-socks5-tunnel tag 2.21.0, commit 74a76b9eca60f34b72f333f8664d353a0c9adf20, MIT) and its
# submodules: lwIP fork 2.2.1.12 (BSD-3-Clause), yaml 0.2.5.4 (MIT), hev-task-system 5.13.0 (MIT).
# This file mirrors the upstream Android.mk / build.mk / configs.mk flags. CMake is used instead of
# ndk-build because ndk-build (GNU make) cannot handle spaces in the project path.
cmake_minimum_required(VERSION 3.18.1)
project(devfriend_net C ASM)

set(HEV ${CMAKE_CURRENT_SOURCE_DIR}/hev-socks5-tunnel)
set(TP ${HEV}/third-part)

set(DF_COMMON_FLAGS -fno-stack-clash-protection)
if(ANDROID_ABI STREQUAL "armeabi-v7a")
  list(APPEND DF_COMMON_FLAGS -mfpu=neon)
endif()

# ---- yaml (static) ----
file(GLOB_RECURSE YAML_SRC CONFIGURE_DEPENDS ${TP}/yaml/src/*.c)
add_library(df_yaml STATIC ${YAML_SRC})
target_include_directories(df_yaml PRIVATE ${TP}/yaml/src PUBLIC ${TP}/yaml/include)
target_compile_options(df_yaml PRIVATE ${DF_COMMON_FLAGS})
target_compile_definitions(df_yaml PRIVATE
  YAML_VERSION_MAJOR=0 YAML_VERSION_MINOR=2 YAML_VERSION_PATCH=5 YAML_VERSION_STRING="0.2.5")

# ---- lwIP (static) ----
file(GLOB_RECURSE LWIP_SRC CONFIGURE_DEPENDS ${TP}/lwip/src/*.c)
add_library(df_lwip STATIC ${LWIP_SRC})
target_include_directories(df_lwip PUBLIC ${TP}/lwip/src/include ${TP}/lwip/src/ports/include)
target_compile_options(df_lwip PRIVATE ${DF_COMMON_FLAGS})
target_compile_definitions(df_lwip PRIVATE FD_SET_DEFINED SOCKLEN_T_DEFINED)

# ---- hev-task-system (static) ----
# Upstream hev-socks5-tunnel/Android.mk sets ENABLE_MEMALLOC_SLICE := 0 for Android: not defined here.
file(GLOB_RECURSE HTS_SRC CONFIGURE_DEPENDS ${TP}/hev-task-system/src/*.c)
# Only the top-level .S dispatcher (it includes the arch-specific .s file). Globbing *.S on a
# case-insensitive file system (Windows) would also pick up every arch/*.s file.
list(APPEND HTS_SRC ${TP}/hev-task-system/src/kern/task/hev-task-execute.S)
add_library(df_hts STATIC ${HTS_SRC})
target_include_directories(df_hts PRIVATE ${TP}/hev-task-system/src PUBLIC ${TP}/hev-task-system/include)
target_compile_options(df_hts PRIVATE ${DF_COMMON_FLAGS} -fvisibility=hidden)
target_compile_definitions(df_hts PRIVATE
  ENABLE_STACK_OVERFLOW_DETECTION ENABLE_IO_SPLICE_SYSCALL
  CONFIG_STACK_BACKEND=STACK_MMAP CONFIG_STACK_OVERFLOW_DETECTION=1
  CONFIG_MEMALLOC_SLICE_ALIGN=16 CONFIG_MEMALLOC_SLICE_MAX_SIZE=4096 CONFIG_MEMALLOC_SLICE_MAX_COUNT=1000
  CONFIG_SCHED_CLOCK=CLOCK_NONE CONFIG_SCHED_IO_POLL_INTERVAL=50000)

# ---- hev-socks5-tunnel (shared, JNI) ----
file(GLOB_RECURSE HEV_SRC CONFIGURE_DEPENDS ${HEV}/src/*.c)
add_library(hev-socks5-tunnel SHARED ${HEV_SRC})
target_include_directories(hev-socks5-tunnel PRIVATE ${HEV}/src ${HEV}/src/misc ${HEV}/src/core/include)
target_compile_options(hev-socks5-tunnel PRIVATE ${DF_COMMON_FLAGS})
# JNI natives are registered on com.devcatstudios.devfriend.network.HevTunnel (see hev-jni.c PKGNAME/CLSNAME).
target_compile_definitions(hev-socks5-tunnel PRIVATE
  ANDROID FD_SET_DEFINED SOCKLEN_T_DEFINED ENABLE_LIBRARY COMMIT_ID="74a76b9"
  PKGNAME=com/devcatstudios/devfriend/network CLSNAME=HevTunnel)
target_link_libraries(hev-socks5-tunnel PRIVATE df_yaml df_lwip df_hts log)
target_link_options(hev-socks5-tunnel PRIVATE -Wl,-z,max-page-size=16384 -Wl,-z,common-page-size=16384)
