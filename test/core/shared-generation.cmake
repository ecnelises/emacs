# SPDX-License-Identifier: GPL-3.0-or-later
cmake_minimum_required(VERSION 3.25)
# Use a private mock checkout so another running build cannot mask a
# missing lock or interfere with the release checks.
set(root "${CMAKE_CURRENT_BINARY_DIR}/generation test")
set(lock "${root}/out/editor-generation.lock")
if(PROBE)
  file(LOCK "${lock}" TIMEOUT 0 RESULT_VARIABLE result)
  if(result STREQUAL "0")
    message(FATAL_ERROR "Child ran outside the generation lock")
  endif()
  if(NOT CMAKE_ARGV5 STREQUAL "two words" OR NOT CMAKE_ARGV6 STREQUAL "a;b")
    message(FATAL_ERROR "Child arguments changed")
  endif()
  return()
endif()

file(COPY "${CMAKE_CURRENT_LIST_DIR}/../../cmake/SharedGeneration.cmake"
     DESTINATION "${root}/cmake")
set(wrapper "${CMAKE_COMMAND}" -P "${root}/cmake/SharedGeneration.cmake" --)
execute_process(COMMAND ${wrapper} "${CMAKE_COMMAND}" -DPROBE=ON
  -P "${CMAKE_CURRENT_LIST_FILE}" -- "two words" "a;b" COMMAND_ERROR_IS_FATAL ANY)
file(LOCK "${lock}" TIMEOUT 0)
file(LOCK "${lock}" RELEASE)

execute_process(COMMAND ${wrapper} "${CMAKE_COMMAND}" -E false
  RESULT_VARIABLE status ERROR_QUIET)
if(status STREQUAL "0")
  message(FATAL_ERROR "Failed generator reported success")
endif()
file(LOCK "${lock}" TIMEOUT 0)
