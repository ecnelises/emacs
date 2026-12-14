if(NOT UNIX OR CMAKE_CROSSCOMPILING OR CMAKE_CONFIGURATION_TYPES)
  message(FATAL_ERROR "The editor bridge requires a native Unix single-config build")
endif()
find_program(GNU_MAKE NAMES gmake make REQUIRED)
execute_process(COMMAND "${GNU_MAKE}" --version OUTPUT_VARIABLE make_version)
if(NOT make_version MATCHES "GNU Make")
  message(FATAL_ERROR "Set GNU_MAKE to a GNU Make executable")
endif()

set(EMACS_CONFIGURE_ARGS "--without-x;--without-ns;--without-native-compilation"
    CACHE STRING "Semicolon-separated editor configure arguments")
set(EMACS_MAKE_JOBS 4 CACHE STRING "Parallelism of the nested GNU Make build")
if(NOT EMACS_MAKE_JOBS MATCHES "^[1-9][0-9]*$")
  message(FATAL_ERROR "EMACS_MAKE_JOBS must be a positive integer")
endif()
set(editor_dir "${CMAKE_CURRENT_BINARY_DIR}/editor")
file(MAKE_DIRECTORY "${editor_dir}")
if(NOT EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/configure" OR
   NOT EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/src/config.in")
  execute_process(COMMAND ./autogen.sh autoconf
    WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}"
    COMMAND_ERROR_IS_FATAL ANY)
endif()
file(CONFIGURE OUTPUT "${editor_dir}/options" CONTENT
  "@CMAKE_C_COMPILER@\n@EMACS_CONFIGURE_ARGS@\n" @ONLY)
add_custom_command(OUTPUT "${editor_dir}/configured"
  COMMAND "${CMAKE_CURRENT_SOURCE_DIR}/configure" "CC=${CMAKE_C_COMPILER}" ${EMACS_CONFIGURE_ARGS}
  COMMAND "${CMAKE_COMMAND}" -E touch configured
  WORKING_DIRECTORY "${editor_dir}"
  DEPENDS configure "${editor_dir}/options"
  USES_TERMINAL VERBATIM)

# The legacy editor links with CC. Supply the runtime chosen by CXX,
# including when a debug build needs exception support for library code.
set(core_libs ${CMAKE_CXX_IMPLICIT_LINK_LIBRARIES})
list(REMOVE_ITEM core_libs ${CMAKE_C_IMPLICIT_LINK_LIBRARIES})
list(TRANSFORM core_libs PREPEND "-l")
list(JOIN core_libs " " core_libs)

file(GENERATE OUTPUT "${editor_dir}/emacs-core.mk" CONTENT
  "EMACS_CORE := $<TARGET_FILE:emacs_core>\nEMACS_CORE_LIBS := ${core_libs}\nEMACS_HEXL := $<TARGET_FILE:hexl>\n")

# Let Make check its own dependencies on every invocation, including Lisp.
add_custom_target(emacs ALL
  COMMAND "${GNU_MAKE}" "-j${EMACS_MAKE_JOBS}" src
  WORKING_DIRECTORY "${editor_dir}"
  DEPENDS emacs_core hexl "${editor_dir}/configured"
  USES_TERMINAL VERBATIM)
if(BUILD_TESTING)
  add_test(NAME editor.module-roots COMMAND "${GNU_MAKE}"
    -C "${editor_dir}/test" check-module-roots)
  set_tests_properties(editor.module-roots PROPERTIES
    SKIP_REGULAR_EXPRESSION "Skipping module roots")
  add_test(NAME editor.window-roots COMMAND "${editor_dir}/src/emacs" -Q --batch
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/window-roots-tests.el"
    -f ert-run-tests-batch-and-exit)
  add_test(NAME editor.buffer-roots COMMAND "${editor_dir}/src/emacs" -Q --batch
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/buffer-roots-tests.el"
    -f ert-run-tests-batch-and-exit)
  add_test(NAME editor.gc COMMAND "${editor_dir}/src/emacs" -Q --batch
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/src/fns-tests.el"
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/src/eval-tests.el"
    --eval "(ert-run-tests-batch-and-exit '(member fns-tests-sort-gc eval-tests-byte-code-being-evaluated-is-protected-from-gc))")
  add_test(NAME editor.hexl COMMAND "${editor_dir}/src/emacs" -Q --batch
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/hexl-tests.el"
    -f ert-run-tests-batch-and-exit)
  add_test(NAME editor.newline COMMAND "${editor_dir}/src/emacs" -Q --batch
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/newline-tests.el"
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/src/search-tests.el"
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/src/cmds-tests.el"
    -f ert-run-tests-batch-and-exit)
endif()
