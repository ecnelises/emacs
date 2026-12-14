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
# Discover the selected backend before generating the native object graph.
set(host_configure "${CMAKE_CURRENT_SOURCE_DIR}/configure")
set(editor_rules "${CMAKE_CURRENT_LIST_DIR}/Editor.mk")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
  "${host_configure}" "${editor_rules}" "${CMAKE_CURRENT_SOURCE_DIR}/src/Makefile.in")
if(NOT EXISTS "${editor_dir}/src/Makefile" OR
   "${editor_dir}/options" IS_NEWER_THAN "${editor_dir}/configured" OR
   "${host_configure}" IS_NEWER_THAN "${editor_dir}/configured")
  execute_process(COMMAND "${host_configure}" "CC=${CMAKE_C_COMPILER}" ${EMACS_CONFIGURE_ARGS}
    WORKING_DIRECTORY "${editor_dir}" COMMAND_ERROR_IS_FATAL ANY)
  file(TOUCH "${editor_dir}/configured")
endif()

set(host_make "${GNU_MAKE}" -C "${editor_dir}/src" -f Makefile -f "${editor_rules}")
execute_process(COMMAND ${host_make} -s cmake-settings
  OUTPUT_VARIABLE settings COMMAND_ERROR_IS_FATAL ANY)
foreach(key C_SOURCES OBJC_SOURCES C_OPTIONS OBJC_OPTIONS
            HOST_LDFLAGS HOST_LIBS HOST_PDUMPER HOST_CODESIGN HOST_BUNDLE)
  if(NOT settings MATCHES "(^|\n)${key}=([^\n]*)")
    message(FATAL_ERROR "Missing ${key} in editor configuration")
  endif()
  set(${key} "${CMAKE_MATCH_2}")
endforeach()
if(NOT C_SOURCES)
  message(FATAL_ERROR "Empty editor source list")
endif()
if(OBJC_SOURCES)
  enable_language(OBJC)
endif()

# GNU Make still owns generated gnulib headers and the symbol table.
set(gnulib "${editor_dir}/lib/libgnu.a")
set(fingerprint "${editor_dir}/lib-src/make-fingerprint")
add_custom_target(editor_headers
  COMMAND "${GNU_MAKE}" "-j${EMACS_MAKE_JOBS}" lib-src
  COMMAND ${host_make} cmake-headers
  WORKING_DIRECTORY "${editor_dir}"
  BYPRODUCTS "${gnulib}" "${fingerprint}" "${editor_dir}/src/globals.h"
             "${editor_dir}/src/gl-stamp" "${editor_dir}/src/buildobj.h"
  DEPENDS hexl USES_TERMINAL VERBATIM)
add_library(editor_objects OBJECT)
add_dependencies(editor_objects editor_headers)
target_compile_definitions(editor_objects PRIVATE EMACS_CORE)
foreach(lang C OBJC)
  if(${lang}_SOURCES)
    separate_arguments(sources UNIX_COMMAND "${${lang}_SOURCES}")
    set(editor_${lang}_sources ${sources})
    list(TRANSFORM sources PREPEND "src/")
    target_sources(editor_objects PRIVATE ${sources})
    # Host flags are relative to editor/src. Preserve repeated -isystem
    # pairs as one shell group to avoid CMake option deduplication.
    string(REPLACE "-I. " "-I${editor_dir}/src " flags "${${lang}_OPTIONS}")
    string(REPLACE "-I../lib " "-I${editor_dir}/lib " flags "${flags}")
    set(editor_${lang}_flags "${flags}")
    target_compile_options(editor_objects PRIVATE
      "$<$<COMPILE_LANGUAGE:${lang}>:SHELL:${flags}>")
  endif()
endforeach()

# The undumped executable must be fingerprinted before signing and
# before Make loads Lisp to create the portable dump.
add_executable(temacs $<TARGET_OBJECTS:editor_objects>)
set_target_properties(temacs PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY "${editor_dir}/src" LINKER_LANGUAGE CXX)
separate_arguments(host_libraries UNIX_COMMAND "${HOST_LIBS}")
target_link_options(temacs PRIVATE "SHELL:${HOST_LDFLAGS}")
target_link_libraries(temacs PRIVATE emacs_core "${gnulib}" ${host_libraries})
add_custom_command(TARGET temacs POST_BUILD
  COMMAND "${CMAKE_COMMAND}" -E make_directory "${editor_dir}/etc" VERBATIM)
if(HOST_PDUMPER STREQUAL "yes")
  set_property(TARGET temacs APPEND PROPERTY LINK_DEPENDS "${fingerprint}")
  add_custom_command(TARGET temacs POST_BUILD
    COMMAND "${fingerprint}" "$<TARGET_FILE:temacs>" VERBATIM)
  if(HOST_CODESIGN STREQUAL "yes")
    add_custom_command(TARGET temacs POST_BUILD
      COMMAND codesign -s - -f "$<TARGET_FILE:temacs>" VERBATIM)
  endif()
endif()

file(GENERATE OUTPUT "${editor_dir}/emacs-core.mk" CONTENT
  "EMACS_TEMACS := 1\nEMACS_HEXL := $<TARGET_FILE:hexl>\n")

# Let Make check its own dependencies on every invocation, including Lisp.
add_custom_target(emacs ALL
  COMMAND "${GNU_MAKE}" "-j${EMACS_MAKE_JOBS}" src
  WORKING_DIRECTORY "${editor_dir}"
  DEPENDS temacs
  USES_TERMINAL VERBATIM)
if(BUILD_TESTING)
  add_test(NAME editor.module-roots COMMAND "${GNU_MAKE}"
    -C "${editor_dir}/test" check-module-roots)
  set_tests_properties(editor.module-roots PROPERTIES
    SKIP_REGULAR_EXPRESSION "Skipping module roots")
  add_test(NAME editor.window-roots COMMAND "${editor_dir}/src/emacs" -Q --batch
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/window-roots-tests.el"
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/src/xdisp-tests.el"
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/src/marker-tests.el"
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/src/terminal-tests.el"
    -f ert-run-tests-batch-and-exit)
  add_test(NAME editor.buffer-roots COMMAND "${editor_dir}/src/emacs" -Q --batch
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/buffer-roots-tests.el"
    -f ert-run-tests-batch-and-exit)
  add_test(NAME editor.reader COMMAND "${editor_dir}/src/emacs" -Q --batch
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/src/lread-tests.el"
    --eval "(ert-run-tests-batch-and-exit '(member lread-marker-stream-lifetime lread-region-callback-roots))")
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

if(APPLE AND HOST_BUNDLE STREQUAL "ns-app")
  add_custom_command(TARGET emacs POST_BUILD
    COMMAND "${CMAKE_COMMAND}" "-Deditor=${editor_dir}"
      "-Dsource_dir=${CMAKE_CURRENT_SOURCE_DIR}"
      -P "${CMAKE_CURRENT_LIST_DIR}/CocoaBundle.cmake" VERBATIM)
  if(BUILD_TESTING)
    add_custom_target(check-cocoa-gui
      COMMAND "${editor_dir}/nextstep/Emacs.app/Contents/MacOS/Emacs"
        -Q --no-splash -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/cocoa-smoke.el"
        -f core-check-cocoa-and-exit
      DEPENDS emacs USES_TERMINAL VERBATIM)
    add_test(NAME editor.cocoa-bundle
      COMMAND "${editor_dir}/nextstep/Emacs.app/Contents/MacOS/Emacs" -Q --batch
        -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/hexl-tests.el"
        --eval "(unless (and (locate-library \"simple\") (file-readable-p (expand-file-name \"DOC\" doc-directory))) (kill-emacs 1))"
        -f ert-run-tests-batch-and-exit)
  endif()
endif()
