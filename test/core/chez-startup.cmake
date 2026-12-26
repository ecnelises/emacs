# SPDX-License-Identifier: GPL-3.0-or-later
# Exercise the installed command grammar without depending on a desktop.
string(RANDOM LENGTH 8 ALPHABET 0123456789abcdef run)
set(dir "${CMAKE_CURRENT_BINARY_DIR}/editor startup ${run}")
file(MAKE_DIRECTORY "${dir}")
set(ENV{CHEZ_EDITOR_STATE} "${dir}/state")
set(ENV{HOME} "${dir}")
unset(ENV{DISPLAY})
unset(ENV{WAYLAND_DISPLAY})
set(ENV{GDK_BACKEND} x11)

file(WRITE "${dir}/-nw" "file-after-double-dash\n")
file(WRITE "${dir}/commands" "(show)\n(quit)\n")
file(WRITE "${dir}/script.scm" [=[
(import (chezscheme))
(unless (equal? (cdr (command-line)) '("-nw" "--gui" "--batch" "two words"))
  (error 'script "Editor switches consumed script arguments" (command-line)))
(display "script-ok")
]=])

function(check_editor pattern)
  execute_process(COMMAND "${EDITOR}" ${ARGN} WORKING_DIRECTORY "${dir}"
    INPUT_FILE "${dir}/commands" OUTPUT_VARIABLE output ERROR_VARIABLE diagnostic
    TIMEOUT 15 RESULT_VARIABLE result ENCODING UTF-8)
  if(NOT result STREQUAL "0" OR NOT output MATCHES "${pattern}")
    message(FATAL_ERROR "revemacs ${ARGN} returned ${result}\n${output}\n${diagnostic}")
  endif()
endfunction()
check_editor("-nw, --tty, --no-window-system" --help)
check_editor("Rev Emacs" --version)
check_editor("file-after-double-dash" --batch -nw -Q -- -nw)
check_editor("file-after-double-dash" --no-window-system --batch -Q -- -nw)
check_editor("file-after-double-dash" --batch --gui -Q -- -nw)
check_editor("script-ok" --gui --script script.scm -nw --gui --batch "two words")

if(UNIX AND NOT APPLE)
  execute_process(COMMAND "${EDITOR}" --gui -Q WORKING_DIRECTORY "${dir}"
    TIMEOUT 10 RESULT_VARIABLE result ERROR_VARIABLE diagnostic)
  if(NOT result STREQUAL "2" OR NOT diagnostic MATCHES "-nw")
    message(FATAL_ERROR "Explicit --gui without a display returned ${result}: ${diagnostic}")
  endif()
endif()
