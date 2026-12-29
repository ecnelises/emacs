# SPDX-License-Identifier: GPL-3.0-or-later
string(RANDOM LENGTH 12 ALPHABET 0123456789abcdef run)
set(dir "${CMAKE_CURRENT_BINARY_DIR}/recovery-${run}")
file(MAKE_DIRECTORY "${dir}")
set(ENV{CHEZ_EDITOR_STATE} "${dir}/state")
set(phases prepare recover verify)
if(SAVE_PROBE)
  set(phases windows)
endif()
foreach(phase IN LISTS phases)
  execute_process(
    COMMAND "${EDITOR}" --script "${CMAKE_CURRENT_LIST_DIR}/${PROBE}.scm"
      "${SHARE}" "${dir}" "${phase}" ${SAVE_PROBE}
    COMMAND_ERROR_IS_FATAL ANY)
endforeach()
file(REMOVE_RECURSE "${dir}")
