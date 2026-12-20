# SPDX-License-Identifier: GPL-3.0-or-later
# Check the source distribution and, where available, the actual Git index.
# Ignore local build products and users' untracked editor configurations.
foreach(file src/eval.c src/bytecode.c src/lisp.h src/pdumper.c lisp/loadup.el
             cmake/Editor.cmake configure.ac scheme/load.el)
  if(EXISTS "${ROOT}/${file}")
    message(FATAL_ERROR "Retired Elisp host file present: ${file}")
  endif()
endforeach()
find_package(Git QUIET)
if(GIT_FOUND AND EXISTS "${ROOT}/.git")
  execute_process(COMMAND "${GIT_EXECUTABLE}" ls-files -- "*.el" "*.elc" "*.eln" "*.pdmp"
                  WORKING_DIRECTORY "${ROOT}" OUTPUT_VARIABLE legacy COMMAND_ERROR_IS_FATAL ANY)
else()
  file(GLOB_RECURSE legacy "${ROOT}/scheme/*.el" "${ROOT}/scheme/*.elc"
                           "${ROOT}/scheme/*.eln" "${ROOT}/scheme/*.pdmp")
endif()
if(legacy)
  message(FATAL_ERROR "Unexpected Elisp payload: ${legacy}")
endif()

file(GLOB old_scheme "${ROOT}/scheme/*.ss" "${ROOT}/scheme/cf/*.sls" "${ROOT}/scheme/cf/*.ss")
if(old_scheme)
  message(FATAL_ERROR "Use .scm for editor sources: ${old_scheme}")
endif()
