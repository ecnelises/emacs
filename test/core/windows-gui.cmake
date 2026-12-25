# SPDX-License-Identifier: GPL-3.0-or-later
string(RANDOM LENGTH 8 ALPHABET 0123456789abcdef run)
set(dir "${CMAKE_CURRENT_BINARY_DIR}/windows-gui-${run}")
file(MAKE_DIRECTORY "${dir}")
set(file "${dir}/窗口编辑 😀.txt")
file(CONFIGURE OUTPUT "${file}" CONTENT "initial\n" NEWLINE_STYLE CRLF)
set(ENV{CHEZ_EDITOR_STATE} "${dir}/state")
execute_process(COMMAND "${PROBE}" "${EDITOR}" "${file}" COMMAND_ERROR_IS_FATAL ANY)
