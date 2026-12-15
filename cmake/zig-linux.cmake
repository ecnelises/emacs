# SPDX-License-Identifier: GPL-3.0-or-later
# Cross-build the standalone Unix helper and portable tests with musl.
set(CMAKE_SYSTEM_NAME Linux)
set(EMACS_LINUX_ARCH "x86_64" CACHE STRING "Linux CPU for Zig (x86_64 or aarch64)")
list(APPEND CMAKE_TRY_COMPILE_PLATFORM_VARIABLES EMACS_LINUX_ARCH)
if(NOT EMACS_LINUX_ARCH MATCHES "^(x86_64|aarch64)$")
  message(FATAL_ERROR "Set EMACS_LINUX_ARCH to x86_64 or aarch64")
endif()
set(CMAKE_SYSTEM_PROCESSOR "${EMACS_LINUX_ARCH}")
set(CMAKE_C_COMPILER zig cc -target "${EMACS_LINUX_ARCH}-linux-musl")
set(CMAKE_CXX_COMPILER zig c++ -target "${EMACS_LINUX_ARCH}-linux-musl")
set(CMAKE_EXE_LINKER_FLAGS_INIT "-static")
# The host ar and ranlib may only understand Mach-O.
find_program(CMAKE_AR NAMES llvm-ar REQUIRED)
find_program(CMAKE_RANLIB NAMES llvm-ranlib REQUIRED)
