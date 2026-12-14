cmake_minimum_required(VERSION 3.25)
project(EmacsEvolution LANGUAGES C CXX)

if(CMAKE_SOURCE_DIR STREQUAL CMAKE_BINARY_DIR)
  message(FATAL_ERROR "Use an out-of-tree build, e.g. cmake -S . -B out")
endif()

add_library(emacs_core STATIC src/core/newline.cpp)
target_compile_features(emacs_core PUBLIC cxx_std_23)
set_target_properties(emacs_core PROPERTIES CXX_EXTENSIONS OFF)
target_include_directories(emacs_core PUBLIC src/core)

include(CTest)
if(BUILD_TESTING)
  add_executable(newline_test test/core/newline.c)
  target_link_libraries(newline_test PRIVATE emacs_core)
  add_test(NAME core.newline COMMAND newline_test)
endif()

option(EMACS_BUILD_EDITOR "Build the host editor through GNU Make" OFF)
if(EMACS_BUILD_EDITOR)
  include(cmake/Editor.cmake)
endif()
