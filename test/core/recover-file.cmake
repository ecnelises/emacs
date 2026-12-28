# SPDX-License-Identifier: GPL-3.0-or-later
string(RANDOM LENGTH 12 ALPHABET 0123456789abcdef run)
set(dir "${CMAKE_CURRENT_BINARY_DIR}/recover-file-${run}")
file(MAKE_DIRECTORY "${dir}")
set(ENV{CHEZ_EDITOR_STATE} "${dir}/state")
foreach(phase prepare recover verify)
  execute_process(
    COMMAND "${EDITOR}" --script "${CMAKE_CURRENT_LIST_DIR}/recover-file.scm"
      "${SHARE}" "${dir}" "${phase}"
    COMMAND_ERROR_IS_FATAL ANY)
endforeach()
file(REMOVE_RECURSE "${dir}")
