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
include("${CMAKE_CURRENT_LIST_DIR}/SharedGeneration.cmake")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
  "${PROJECT_SOURCE_DIR}/configure.ac")
if(NOT EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/configure" OR
   "${PROJECT_SOURCE_DIR}/configure.ac" IS_NEWER_THAN "${PROJECT_SOURCE_DIR}/configure" OR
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
  "${host_configure}" "${PROJECT_SOURCE_DIR}/Makefile.in"
  "${PROJECT_SOURCE_DIR}/lib/Makefile.in" "${PROJECT_SOURCE_DIR}/lib/gnulib.mk.in"
  "${PROJECT_SOURCE_DIR}/lib-src/Makefile.in" "${PROJECT_SOURCE_DIR}/src/Makefile.in")
if(NOT EXISTS "${editor_dir}/src/Makefile" OR
   "${editor_dir}/options" IS_NEWER_THAN "${editor_dir}/configured" OR
   "${host_configure}" IS_NEWER_THAN "${editor_dir}/configured")
  execute_process(COMMAND "${host_configure}" "CC=${CMAKE_C_COMPILER}" ${EMACS_CONFIGURE_ARGS}
    WORKING_DIRECTORY "${editor_dir}" COMMAND_ERROR_IS_FATAL ANY)
  file(TOUCH "${editor_dir}/configured")
endif()

# Refresh all configured Makefiles together before reading their selections.
execute_process(COMMAND "${GNU_MAKE}" -s -C "${editor_dir}" Makefile
  COMMAND_ERROR_IS_FATAL ANY)

file(LOCK "${editor_generation_lock}" RELEASE)

function(read_host_settings directory rules target)
  set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${rules}")
  execute_process(COMMAND "${GNU_MAKE}" -s -C "${directory}" -f Makefile -f "${rules}" "${target}"
    OUTPUT_VARIABLE settings COMMAND_ERROR_IS_FATAL ANY)
  foreach(key IN LISTS ARGN)
    if(NOT settings MATCHES "(^|\n)${key}=([^\n]*)")
      message(FATAL_ERROR "Missing ${key} from ${target}")
    endif()
    set(${key} "${CMAKE_MATCH_2}" PARENT_SCOPE)
  endforeach()
endfunction()

# Host include flags are relative to the Makefile's build directory.
function(host_include_paths result directory flags)
  string(REPLACE "-I. " "-I${directory} " flags "${flags} ")
  foreach(dir src lib)
    string(REPLACE "-I../${dir} " "-I${editor_dir}/${dir} " flags "${flags}")
  endforeach()
  string(STRIP "${flags}" flags)
  set(${result} "${flags}" PARENT_SCOPE)
endfunction()

set(host_make "${GNU_MAKE}" -C "${editor_dir}/src" -f Makefile -f "${editor_rules}")
read_host_settings("${editor_dir}/src" "${editor_rules}" cmake-settings
  C_SOURCES OBJC_SOURCES C_OPTIONS OBJC_OPTIONS TREE_SITTER_LIBS TREE_SITTER_CFLAGS
  HOST_LDFLAGS HOST_LIBS HOST_PDUMPER HOST_CODESIGN HOST_BUNDLE
  DOC_OBJECTS MACHINE_OBJECTS BUILD_OBJECTS
  HOST_CHECK_STRUCTS STRUCT_HEADERS HOST_AWK
  HOST_BUILD_DETAILS HOST_DUMPING HOST_NATIVE_COMP HOST_SYSTEM)
if(NOT C_SOURCES)
  message(FATAL_ERROR "Empty editor source list")
endif()
if(OBJC_SOURCES)
  enable_language(OBJC)
endif()

include("${CMAKE_CURRENT_LIST_DIR}/Gnulib.cmake")
include("${CMAKE_CURRENT_LIST_DIR}/HostTools.cmake")
include("${CMAKE_CURRENT_LIST_DIR}/EditorData.cmake")
add_library(editor_objects OBJECT)
add_dependencies(editor_objects editor_headers)
target_compile_definitions(editor_objects PRIVATE EMACS_CORE)
foreach(lang C OBJC)
  if(${lang}_SOURCES)
    separate_arguments(sources UNIX_COMMAND "${${lang}_SOURCES}")
    set(editor_${lang}_sources ${sources})
    list(TRANSFORM sources PREPEND "src/")
    target_sources(editor_objects PRIVATE ${sources})
    # Preserve repeated -isystem pairs as one shell group.
    host_include_paths(flags "${editor_dir}/src" "${${lang}_OPTIONS}")
    set(editor_${lang}_flags "${flags}")
    target_compile_options(editor_objects PRIVATE
      "$<$<COMPILE_LANGUAGE:${lang}>:SHELL:${flags}>")
  endif()
endforeach()

# The undumped executable must be fingerprinted before signing and
# before temacs loads Lisp to create the portable dump.
add_executable(temacs $<TARGET_OBJECTS:editor_objects>)
set_target_properties(temacs PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY "${editor_dir}/src" LINKER_LANGUAGE CXX)
separate_arguments(host_libraries UNIX_COMMAND "${HOST_LIBS}")
target_link_options(temacs PRIVATE "SHELL:${HOST_LDFLAGS}")
target_link_libraries(temacs PRIVATE emacs_core editor_gnulib ${host_libraries})
if(TREE_SITTER_LIBS)
  find_package(Threads REQUIRED)
  target_sources(temacs PRIVATE src/treesit-worker.cpp)
  target_compile_options(temacs PRIVATE "$<$<COMPILE_LANGUAGE:CXX>:SHELL:${TREE_SITTER_CFLAGS}>")
  target_link_libraries(temacs PRIVATE Threads::Threads)
  if(BUILD_TESTING)
    add_executable(treesit_worker_test test/core/treesit-worker.cpp src/treesit-worker.cpp)
    target_include_directories(treesit_worker_test PRIVATE src)
    target_compile_options(treesit_worker_test PRIVATE "SHELL:${TREE_SITTER_CFLAGS}")
    separate_arguments(treesit_libraries UNIX_COMMAND "${TREE_SITTER_LIBS}")
    target_link_libraries(treesit_worker_test PRIVATE emacs_core Threads::Threads
      ${treesit_libraries} ${CMAKE_DL_LIBS})
    add_test(NAME editor.treesit-worker COMMAND treesit_worker_test)
    add_test(NAME editor.treesit-languages COMMAND treesit_worker_test --languages)
    set_tests_properties(editor.treesit-worker editor.treesit-languages
      PROPERTIES SKIP_RETURN_CODE 77 TIMEOUT 30)
  endif()
endif()
if(APPLE AND "nsterm.m" IN_LIST editor_OBJC_sources)
  enable_language(OBJCXX)
  set_target_properties(temacs PROPERTIES OBJCXX_STANDARD 23 OBJCXX_STANDARD_REQUIRED ON)
  target_compile_definitions(temacs PRIVATE EMACS_CORE)
  target_sources(temacs PRIVATE src/nsmetal.m src/nsglyphatlas.m src/nsframescene.mm)
  set_source_files_properties(src/nsmetal.m src/nsglyphatlas.m src/nsframescene.mm PROPERTIES COMPILE_OPTIONS "-fobjc-arc")
  target_link_libraries(temacs PRIVATE "-framework Metal")
endif()
if(HOST_PDUMPER STREQUAL "yes")
  set_property(TARGET temacs APPEND PROPERTY LINK_DEPENDS "$<TARGET_FILE:make-fingerprint>")
  add_custom_command(TARGET temacs POST_BUILD
    COMMAND make-fingerprint "$<TARGET_FILE:temacs>" VERBATIM)
  if(HOST_CODESIGN STREQUAL "yes")
    add_custom_command(TARGET temacs POST_BUILD
      COMMAND codesign -s - -f "$<TARGET_FILE:temacs>" VERBATIM)
  endif()
endif()

if(HOST_DUMPING STREQUAL "pdumper" AND NOT HOST_NATIVE_COMP STREQUAL "yes"
   AND NOT HOST_SYSTEM MATCHES "^(cygwin|haiku|android)$")
  set(native_dump 1)
  include("${CMAKE_CURRENT_LIST_DIR}/PortableDump.cmake")
else()
  # Native compilation has an additional bootstrap cycle for .eln files.
  set(native_dump "")
  add_custom_target(emacs-elisp ALL
    COMMAND ${shared_generation} "${GNU_MAKE}" "-j${EMACS_MAKE_JOBS}" src
    WORKING_DIRECTORY "${editor_dir}"
    DEPENDS temacs editor_tools editor_doc
    USES_TERMINAL VERBATIM)
endif()
file(GENERATE OUTPUT "${editor_dir}/emacs-core.mk" CONTENT
  "EMACS_TEMACS := 1\nEMACS_NATIVE_TOOLS := ${native_tool_names}\nEMACS_NATIVE_DUMP := ${native_dump}\n")

if(BUILD_TESTING)
  add_test(NAME editor.generation-lock
    COMMAND "${CMAKE_COMMAND}" -P "${PROJECT_SOURCE_DIR}/test/core/shared-generation.cmake")
  set_tests_properties(editor.generation-lock PROPERTIES TIMEOUT 15)
  add_custom_target(check-tty-keyboard
    COMMAND "${editor_dir}/src/emacs" -Q --batch
      -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/tty-keyboard.el"
      -f core-keyboard-check
    DEPENDS emacs-elisp USES_TERMINAL VERBATIM)
  add_custom_target(check-tty-colors
    COMMAND "${editor_dir}/src/emacs" -Q --batch
      -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/tty-colors.el"
      -f core-tty-color-check
    DEPENDS emacs-elisp USES_TERMINAL VERBATIM)
  add_custom_target(bench-tty-split-scroll
    COMMAND "${editor_dir}/src/emacs" -Q --batch
      -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/tty-scroll-benchmark.el"
      -f core-tty-split-benchmark
    DEPENDS emacs-elisp USES_TERMINAL VERBATIM)
  add_custom_target(bench-tty-scroll
    COMMAND "${editor_dir}/src/emacs" -Q --batch
      -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/tty-scroll-benchmark.el"
      -f core-tty-scroll-benchmark
    DEPENDS emacs-elisp USES_TERMINAL VERBATIM)
  add_custom_target(check-tty-layout
    COMMAND "${editor_dir}/src/emacs" -Q --batch
      -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/tty-layout.el"
      -f core-tty-check
    DEPENDS emacs-elisp USES_TERMINAL VERBATIM)
  find_program(EMACS_TIC_EXECUTABLE tic)
  if(EMACS_TIC_EXECUTABLE)
    set(test_terminfo "${CMAKE_CURRENT_BINARY_DIR}/test-terminfo")
    if(TARGET editor_services)
      add_custom_target(check-tty-drivers
        COMMAND "${EMACS_TIC_EXECUTABLE}" -x -o "${test_terminfo}"
          "${CMAKE_CURRENT_SOURCE_DIR}/test/core/tty-drivers.ti"
        COMMAND "${CMAKE_COMMAND}" -E env "TERMINFO=${test_terminfo}"
          "EMACS_TEST_SERVICES=${service_dir}"
          "${editor_dir}/src/emacs" -Q --batch
          -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/tty-layout.el"
          -f core-tty-check-drivers
        DEPENDS emacs-elisp USES_TERMINAL VERBATIM)
    endif()
    add_custom_target(check-tty-rgb
      COMMAND "${EMACS_TIC_EXECUTABLE}" -x -o "${test_terminfo}"
        "${CMAKE_CURRENT_SOURCE_DIR}/test/core/tty-rgb.ti"
      COMMAND "${CMAKE_COMMAND}" -E env "TERMINFO=${test_terminfo}"
        "${editor_dir}/src/emacs" -Q --batch
        -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/tty-colors.el"
        -f core-tty-rgb-check
      DEPENDS emacs-elisp USES_TERMINAL VERBATIM)
    add_custom_target(check-tty-sync
      COMMAND "${EMACS_TIC_EXECUTABLE}" -x -o "${test_terminfo}"
        "${CMAKE_CURRENT_SOURCE_DIR}/test/core/tty-sync.ti"
      COMMAND "${CMAKE_COMMAND}" -E env "TERMINFO=${test_terminfo}"
        "${editor_dir}/src/emacs" -Q --batch
        -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/tty-layout.el"
        -f core-tty-check-sync
        -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/tty-keyboard.el"
        -f core-keyboard-check-sync
      DEPENDS emacs-elisp USES_TERMINAL VERBATIM)
  endif()
  # Run the GC-heavy editing cases separately under the same deadline.
  # Complementary ERT selectors also cover newly added tests.
  set(snapshot_edits [=[(or "^core-snapshot-substitute-" "^core-snapshot-transpose-" "^core-snapshot-undo-")]=])
  set(snapshot_io [=[(or "^core-snapshot-file-" "^core-snapshot-decode-" "^core-snapshot-encode-")]=])
  add_test(NAME editor.snapshot COMMAND "${editor_dir}/src/emacs" -Q --batch
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/snapshot-tests.el"
    --eval "(ert-run-tests-batch-and-exit '(not (or ${snapshot_edits} ${snapshot_io})))")
  add_test(NAME editor.snapshot-edits COMMAND "${editor_dir}/src/emacs" -Q --batch
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/snapshot-tests.el"
    --eval "(ert-run-tests-batch-and-exit '${snapshot_edits})")
  add_test(NAME editor.snapshot-io COMMAND "${editor_dir}/src/emacs" -Q --batch
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/snapshot-tests.el"
    --eval "(ert-run-tests-batch-and-exit '${snapshot_io})")
  set_tests_properties(editor.snapshot editor.snapshot-edits editor.snapshot-io
    PROPERTIES TIMEOUT 20)
  add_test(NAME editor.encoding-ranges COMMAND "${editor_dir}/src/emacs" -Q --batch
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/encoding-range-tests.el"
    -f ert-run-tests-batch-and-exit)
  set_tests_properties(editor.encoding-ranges PROPERTIES TIMEOUT 20)
  add_test(NAME editor.process-decoding COMMAND "${editor_dir}/src/emacs" -Q --batch
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/process-decoding-tests.el"
    -f ert-run-tests-batch-and-exit)
  add_test(NAME editor.peer COMMAND "${editor_dir}/src/emacs" -Q --batch
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/peer-tests.el"
    -f ert-run-tests-batch-and-exit)
  add_test(NAME editor.workspace COMMAND "${editor_dir}/src/emacs" -Q --batch
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/workspace-tests.el"
    -f ert-run-tests-batch-and-exit)
  set_tests_properties(editor.process-decoding editor.peer editor.workspace PROPERTIES TIMEOUT 20)
  add_test(NAME editor.peer-pipe COMMAND "${editor_dir}/src/emacs" -Q --batch
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/peer-rpc-tests.el"
    -f cf-rpc-test-run)
  set_tests_properties(editor.peer-pipe PROPERTIES TIMEOUT 30 SKIP_RETURN_CODE 77)
  if(TARGET emacs-remote)
    add_test(NAME editor.remote-pages COMMAND "${editor_dir}/src/emacs" -Q --batch
      -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/remote-tests.el"
      -f ert-run-tests-batch-and-exit)
    set_tests_properties(editor.remote-pages PROPERTIES TIMEOUT 30)
  endif()
  add_test(NAME editor.file-async COMMAND "${editor_dir}/src/emacs" -Q --batch
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/file-async-tests.el"
    -f ert-run-tests-batch-and-exit)
  set_tests_properties(editor.file-async PROPERTIES TIMEOUT 30)
  add_test(NAME editor.file-save COMMAND "${editor_dir}/src/emacs" -Q --batch
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/file-save-tests.el"
    -f ert-run-tests-batch-and-exit)
  set_tests_properties(editor.file-save PROPERTIES TIMEOUT 30)
  add_test(NAME editor.native-terminal COMMAND "${editor_dir}/src/emacs" -Q --batch
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/native-terminal-tests.el"
    -f ert-run-tests-batch-and-exit)
  set_tests_properties(editor.native-terminal PROPERTIES TIMEOUT 25)
  add_test(NAME editor.cjk COMMAND "${editor_dir}/src/emacs" -Q --batch
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/cjk-tests.el"
    -f ert-run-tests-batch-and-exit)
  add_test(NAME editor.utf16 COMMAND "${editor_dir}/src/emacs" -Q --batch
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/utf16-tests.el"
    -f ert-run-tests-batch-and-exit)
  add_test(NAME editor.eglot-review COMMAND "${editor_dir}/src/emacs" -Q --batch
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/eglot-review-tests.el"
    -f ert-run-tests-batch-and-exit)
  set_tests_properties(editor.eglot-review PROPERTIES TIMEOUT 45)
  set(service_tests "${CMAKE_CURRENT_SOURCE_DIR}/test/core/services-tests.el")
  add_test(NAME editor.services COMMAND "${editor_dir}/src/emacs" -Q --batch
    -l "${service_tests}"
    --eval "(ert-run-tests-batch-and-exit '(not \"^cf-chez-\"))")
  add_test(NAME editor.jsonrpc-process COMMAND "${editor_dir}/src/emacs" -Q --batch
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/lisp/jsonrpc-tests.el"
    --eval "(ert-run-tests-batch-and-exit 'jsonrpc-jank-async-process)")
  set_tests_properties(editor.jsonrpc-process PROPERTIES TIMEOUT 15
    ENVIRONMENT "PYTHONDONTWRITEBYTECODE=1"
    SKIP_REGULAR_EXPRESSION "SKIPPED +jsonrpc-jank-async-process")
  add_test(NAME editor.chez COMMAND "${editor_dir}/src/emacs" -Q --batch
    -l "${service_tests}" -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/chez-worker-tests.el"
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/chez-edit-tests.el"
    -f cf-test-run-chez)
  set_tests_properties(editor.services editor.chez PROPERTIES TIMEOUT 20)
  set_tests_properties(editor.chez PROPERTIES SKIP_RETURN_CODE 77)
  if(EMACS_CHEZ_EXECUTABLE)
    add_test(NAME editor.scheme-init COMMAND "${editor_dir}/src/emacs" --batch
      "--scheme-init=${PROJECT_SOURCE_DIR}/tools/chez/init.ss"
      -l "${PROJECT_SOURCE_DIR}/test/core/scheme-init.el")
    set_tests_properties(editor.scheme-init PROPERTIES TIMEOUT 15
      ENVIRONMENT "EMACS_CHEZ=${EMACS_CHEZ_EXECUTABLE}")
    set_tests_properties(editor.chez PROPERTIES
      ENVIRONMENT "EMACS_TEST_CHEZ=${EMACS_CHEZ_EXECUTABLE}")
  endif()
  add_test(NAME editor.module-roots COMMAND "${GNU_MAKE}"
    -C "${editor_dir}/test" check-module-roots)
  set_tests_properties(editor.module-roots PROPERTIES
    SKIP_REGULAR_EXPRESSION "Skipping module roots")
  add_test(NAME editor.sqlite-bindings COMMAND "${editor_dir}/src/emacs" -Q --batch
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/src/sqlite-tests.el"
    --eval "(ert-run-tests-batch-and-exit 'sqlite-binding-ownership)")
  set_tests_properties(editor.sqlite-bindings PROPERTIES
    SKIP_REGULAR_EXPRESSION "SKIPPED +sqlite-binding-ownership")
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
  add_test(NAME editor.gc-incremental COMMAND "${editor_dir}/src/emacs" -Q --batch
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/gc-incremental-tests.el"
    -f ert-run-tests-batch-and-exit)
  add_test(NAME editor.gc-barrier COMMAND "${editor_dir}/src/emacs" -Q --batch
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/gc-barrier-tests.el"
    -f ert-run-tests-batch-and-exit)
  add_test(NAME editor.vm-roots COMMAND "${editor_dir}/src/emacs" -Q --batch
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/vm-roots-tests.el"
    -f ert-run-tests-batch-and-exit)
  add_test(NAME editor.gc COMMAND "${editor_dir}/src/emacs" -Q --batch
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/src/alloc-tests.el"
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/src/fns-tests.el"
    -l "${CMAKE_CURRENT_SOURCE_DIR}/test/src/eval-tests.el"
    --eval [=[(ert-run-tests-batch-and-exit
               '(member alloc-tests-sparse-mark-stack
                        alloc-tests-repeated-roots-and-block-reuse
                        alloc-tests-free-run-invalidation
                        fns-tests-weak-key-removal fns-tests-weak-value-removal
                        fns-tests-weak-and-removal fns-tests-weak-or-removal
                        fns-tests-sort-gc
                        eval-tests-byte-code-being-evaluated-is-protected-from-gc))]=])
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
  add_custom_command(TARGET emacs-elisp POST_BUILD
    COMMAND "${CMAKE_COMMAND}" "-Deditor=${editor_dir}"
      "-Dsource_dir=${CMAKE_CURRENT_SOURCE_DIR}"
      -P "${CMAKE_CURRENT_LIST_DIR}/CocoaBundle.cmake" VERBATIM)
  if(BUILD_TESTING)
    add_executable(scene_record_bench test/core/scene-record.m
      src/nsmetal.m src/nsframescene.mm src/nsglyphatlas.m)
    set_target_properties(scene_record_bench PROPERTIES OBJCXX_STANDARD 23 OBJCXX_STANDARD_REQUIRED ON)
    target_include_directories(scene_record_bench PRIVATE src)
    target_compile_options(scene_record_bench PRIVATE -fobjc-arc)
    target_link_libraries(scene_record_bench PRIVATE emacs_core "-framework Cocoa"
      "-framework Metal" "-framework IOSurface" "-framework QuartzCore" "-framework CoreText")
    add_test(NAME editor.scene-record COMMAND scene_record_bench --check)
    add_custom_target(benchmark-cocoa-scene
      COMMAND "$<TARGET_FILE:scene_record_bench>"
      DEPENDS scene_record_bench USES_TERMINAL VERBATIM)

    add_executable(glyph_atlas_test EXCLUDE_FROM_ALL
      test/core/glyph-atlas.m src/nsglyphatlas.m)
    target_include_directories(glyph_atlas_test PRIVATE src)
    target_compile_options(glyph_atlas_test PRIVATE -fobjc-arc)
    target_link_libraries(glyph_atlas_test PRIVATE emacs_core
      "-framework Cocoa" "-framework CoreText" "-framework Metal")
    add_custom_target(check-cocoa-atlas
      COMMAND "$<TARGET_FILE:glyph_atlas_test>"
      DEPENDS glyph_atlas_test USES_TERMINAL VERBATIM)
    add_custom_target(bench-cocoa-face
      COMMAND "${CMAKE_COMMAND}" -E env --unset=EMACS_COCOA_METAL
        "${editor_dir}/nextstep/Emacs.app/Contents/MacOS/Emacs"
        -Q --no-splash -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/cocoa-face-bench.el"
        -f core-cocoa-face-and-exit
      DEPENDS emacs-elisp USES_TERMINAL VERBATIM)
    if("emacs-module.c" IN_LIST editor_C_sources)
      add_library(cocoa_input_probe MODULE EXCLUDE_FROM_ALL test/core/cocoa-input.m)
      target_include_directories(cocoa_input_probe PRIVATE "${editor_dir}/src")
      target_link_libraries(cocoa_input_probe PRIVATE "-framework Cocoa" "-framework CoreText"
        "-framework IOSurface" "-framework QuartzCore")
      set(cocoa_probe_args -l "$<TARGET_FILE:cocoa_input_probe>")
      set(scroll_command
        "${editor_dir}/nextstep/Emacs.app/Contents/MacOS/Emacs"
        -Q --no-splash ${cocoa_probe_args} -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/cocoa-scroll.el"
        -f core-cocoa-scroll-and-exit)
      add_custom_target(bench-cocoa-scroll
        COMMAND "${CMAKE_COMMAND}" -E env --unset=EMACS_COCOA_METAL ${scroll_command}
        COMMAND "${CMAKE_COMMAND}" -E env EMACS_COCOA_METAL=atlas ${scroll_command}
        DEPENDS emacs-elisp cocoa_input_probe USES_TERMINAL VERBATIM)

      foreach(workload IN ITEMS input replace key-cost)
        add_custom_target(bench-cocoa-${workload}
          COMMAND "${CMAKE_COMMAND}" -E env EMACS_COCOA_METAL=atlas
            "${editor_dir}/nextstep/Emacs.app/Contents/MacOS/Emacs"
            -Q --no-splash ${cocoa_probe_args} -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/cocoa-scroll.el"
            -f core-cocoa-${workload}-and-exit
          DEPENDS emacs-elisp cocoa_input_probe USES_TERMINAL VERBATIM)
      endforeach()

      set(repaint_command
        "${editor_dir}/nextstep/Emacs.app/Contents/MacOS/Emacs"
        -Q --no-splash ${cocoa_probe_args} -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/cocoa-smoke.el"
        -f core-cocoa-repaint-and-exit)
      add_custom_target(bench-cocoa-repaint
        COMMAND "${CMAKE_COMMAND}" -E env EMACS_COCOA_METAL=1 ${repaint_command}
        COMMAND "${CMAKE_COMMAND}" -E env EMACS_COCOA_METAL=atlas
          EMACS_COCOA_RASTER_CACHE=0 ${repaint_command}
        COMMAND "${CMAKE_COMMAND}" -E env EMACS_COCOA_METAL=atlas
          EMACS_COCOA_RASTER_CACHE=1 ${repaint_command}
        DEPENDS emacs-elisp cocoa_input_probe USES_TERMINAL VERBATIM)
      add_custom_target(check-cocoa-metal
        COMMAND "${CMAKE_COMMAND}" -E env EMACS_COCOA_METAL=verify
          "${editor_dir}/nextstep/Emacs.app/Contents/MacOS/Emacs"
          -Q --no-splash ${cocoa_probe_args} -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/cocoa-smoke.el"
          -f core-check-cocoa-and-exit
        DEPENDS emacs-elisp cocoa_input_probe check-cocoa-atlas USES_TERMINAL VERBATIM)
    endif()
    add_custom_target(check-cocoa-gui
      COMMAND "${CMAKE_COMMAND}" -E env --unset=EMACS_COCOA_METAL EMACS_COCOA_VERIFY_REPAIR=1
        "${editor_dir}/nextstep/Emacs.app/Contents/MacOS/Emacs"
        -Q --no-splash ${cocoa_probe_args} -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/cocoa-smoke.el"
        -f core-check-cocoa-and-exit
      DEPENDS emacs-elisp USES_TERMINAL VERBATIM)
    if(TARGET editor_services)
      add_test(NAME editor.cocoa-bytecode COMMAND ${run_clean}
        "${editor_dir}/nextstep/Emacs.app/Contents/MacOS/Emacs" -Q --batch
        -l "${PROJECT_SOURCE_DIR}/test/core/service-bytecode.el"
        -f core-check-service-bytecode ${service_bytecode})
    endif()
    add_test(NAME editor.cocoa-bundle
      COMMAND "${editor_dir}/nextstep/Emacs.app/Contents/MacOS/Emacs" -Q --batch
        -l "${CMAKE_CURRENT_SOURCE_DIR}/test/core/hexl-tests.el"
        --eval "(unless (and (locate-library \"simple\") (file-readable-p (expand-file-name \"DOC\" doc-directory))) (kill-emacs 1))"
        -f ert-run-tests-batch-and-exit)
  endif()
endif()
