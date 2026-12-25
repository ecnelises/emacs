# SPDX-License-Identifier: GPL-3.0-or-later
set(dir "${CMAKE_CURRENT_BINARY_DIR}/hexl-test")
file(MAKE_DIRECTORY "${dir}")
file(CONFIGURE OUTPUT "${dir}/sample" CONTENT "Hello\n" NEWLINE_STYLE UNIX)
execute_process(COMMAND "${HEXL}" INPUT_FILE "${dir}/sample"
  OUTPUT_VARIABLE dump COMMAND_ERROR_IS_FATAL ANY)
if(NOT dump STREQUAL "00000000: 4865 6c6c 6f0a                           Hello.\n")
  message(FATAL_ERROR "Unexpected default dump: ${dump}")
endif()

# Use an executable as a binary fixture, including embedded NULs.
file(SHA256 "${HEXL}" expected)
foreach(bits IN ITEMS 8 16 32 64)
  set(group "-group-by-${bits}-bits")
  execute_process(COMMAND "${HEXL}" "${group}" -iso "${HEXL}"
    COMMAND "${HEXL}" "${group}" -de
    OUTPUT_FILE "${dir}/decoded" COMMAND_ERROR_IS_FATAL ANY)
  file(SHA256 "${dir}/decoded" actual)
  if(NOT actual STREQUAL expected)
    message(FATAL_ERROR "Failed ${bits}-bit round trip")
  endif()
endforeach()

# Continue with the next input on error, retaining failure status.
execute_process(COMMAND "${HEXL}" "${dir}/missing" "${dir}/sample"
  RESULT_VARIABLE status OUTPUT_VARIABLE after_error ERROR_QUIET TIMEOUT 3)
if(NOT status STREQUAL "1" OR NOT after_error STREQUAL dump)
  message(FATAL_ERROR "Unexpected recovery after missing file: ${status}")
endif()
