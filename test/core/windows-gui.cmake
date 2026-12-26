# SPDX-License-Identifier: GPL-3.0-or-later
string(RANDOM LENGTH 8 ALPHABET 0123456789abcdef run)
set(dir "${CMAKE_CURRENT_BINARY_DIR}/windows-gui-${run}")
file(MAKE_DIRECTORY "${dir}")
set(file "${dir}/窗口编辑 😀.txt")
file(CONFIGURE OUTPUT "${file}" CONTENT "initial\n" NEWLINE_STYLE CRLF)
# This path never runs the editor's GUI cleanup. A hidden console still
# has a code page and a process list, and must fail the allocation test.
file(WRITE "${dir}/console.scm" [=[
(import (chezscheme))
(load-shared-object "kernel32.dll")
(when (or (positive? ((foreign-procedure "GetConsoleCP" () unsigned)))
          (positive? ((foreign-procedure "GetConsoleProcessList" (u8* unsigned) unsigned)
                      (make-bytevector 4) 1)))
  (exit 1))
]=])
set(ENV{CHEZ_EDITOR_STATE} "${dir}/state")
set(ENV{HOME} "${dir}")
set(ENV{USERPROFILE} "${dir}")
set(ENV{XDG_CONFIG_HOME} "${dir}/config")
unset(ENV{CHEZ_EDITOR_PROFILE})
set(ENV{TEST_OUTPUT_DIR} "${dir}")
set(ENV{SHELL} "$ENV{ComSpec}")
execute_process(COMMAND "${PROBE}" "${EDITOR}" "${file}" "${dir}/console.scm"
  COMMAND_ERROR_IS_FATAL ANY)
