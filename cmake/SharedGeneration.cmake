# The configured Make rules still publish Lisp and charset files in the
# checkout.  All out-of-tree editor builds of this checkout use the same
# advisory lock.  Only the parent holds it, never the nested Make jobs.
cmake_minimum_required(VERSION 3.25)
get_filename_component(checkout "${CMAKE_CURRENT_LIST_DIR}/.." ABSOLUTE)
set(editor_generation_lock "${checkout}/out/editor-generation.lock")
file(LOCK "${editor_generation_lock}" GUARD PROCESS)

if(CMAKE_SCRIPT_MODE_FILE)
  # cmake -P SharedGeneration.cmake -- program [argument ...]
  if(NOT CMAKE_ARGV3 STREQUAL "--" OR CMAKE_ARGC LESS 5)
    message(FATAL_ERROR "Expected -- followed by a command")
  endif()
  math(EXPR last "${CMAKE_ARGC} - 1")
  set(command)
  foreach(i RANGE 4 ${last})
    string(REPLACE ";" "\\;" arg "${CMAKE_ARGV${i}}")
    list(APPEND command "${arg}")
  endforeach()
  execute_process(COMMAND ${command} COMMAND_ERROR_IS_FATAL ANY)
else()
  # The including configure process releases this after refreshing the
  # host files.  Build steps acquire it independently at execution time.
  set(shared_generation "${CMAKE_COMMAND}" -P "${CMAKE_CURRENT_LIST_FILE}" --)
endif()
