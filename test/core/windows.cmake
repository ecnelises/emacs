# SPDX-License-Identifier: GPL-3.0-or-later
string(RANDOM LENGTH 8 ALPHABET 0123456789abcdef run)
set(dir "${CMAKE_CURRENT_BINARY_DIR}/windows-editor-${run}")
file(MAKE_DIRECTORY "${dir}")
set(file "${dir}/编辑 😀.txt")
file(CONFIGURE OUTPUT "${file}" CONTENT "初始 😀\n" NEWLINE_STYLE UNIX)
file(CONFIGURE OUTPUT "${dir}/commands" CONTENT "(show)\n(quit)\n" NEWLINE_STYLE UNIX)

set(ENV{CHEZ_EDITOR_STATE} "${dir}/state")
execute_process(COMMAND "${EDITOR}" --batch -Q -- "${file}"
  INPUT_FILE "${dir}/commands" OUTPUT_VARIABLE batch ENCODING UTF-8 COMMAND_ERROR_IS_FATAL ANY)
if(NOT batch MATCHES "初始 😀")
  message(FATAL_ERROR "Unicode file did not appear in the batch buffer: ${batch}")
endif()

execute_process(COMMAND "${EDITOR}" --script "${SCRIPT}" "${SHARE}" "${file}"
  "${dir}/state" COMMAND_ERROR_IS_FATAL ANY)

set(tty_file "${dir}/终端编辑 😀.txt")
file(CONFIGURE OUTPUT "${tty_file}" CONTENT "initial\n" NEWLINE_STYLE CRLF)
execute_process(COMMAND "${TTY_TEST}" "${EDITOR}" "${tty_file}"
  COMMAND_ERROR_IS_FATAL ANY)
file(READ "${tty_file}" edited HEX)
string(HEX "Hi😀中!文initial\r\n" expected)
if(NOT edited STREQUAL expected)
  message(FATAL_ERROR "Unexpected ConPTY edit: ${edited} instead of ${expected}")
endif()
