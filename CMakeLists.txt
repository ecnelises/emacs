cmake_minimum_required(VERSION 3.25)
project(EmacsEvolution LANGUAGES C CXX)

if(MSVC)
  add_compile_options("$<$<COMPILE_LANGUAGE:C,CXX>:/utf-8>")
  # When cl prints UTF-8 to a localized console, CMake can decode its
  # /showIncludes prefix twice. Ninja then silently records zero headers.
  # Match the compiler's actual UTF-8 output. Keep CMake's code-page
  # conversion for compilers emitting a legacy encoding.
  if(CMAKE_GENERATOR MATCHES "^Ninja" AND CMAKE_CXX_COMPILER_ID STREQUAL "MSVC"
      AND NOT CMAKE_CL_SHOWINCLUDES_PREFIX MATCHES "^[ -~]+$")
    set(probe "${CMAKE_CURRENT_BINARY_DIR}/CMakeFiles/rev-includes")
    file(WRITE "${probe}.cpp" "#include <stddef.h>\n")
    execute_process(COMMAND "${CMAKE_CXX_COMPILER}" /nologo /showIncludes /Zs "${probe}.cpp"
                    OUTPUT_FILE "${probe}.txt" ERROR_QUIET RESULT_VARIABLE result)
    if(result EQUAL 0)
      file(STRINGS "${probe}.txt" lines ENCODING UTF-8)
      file(READ "${probe}.txt" raw)
      foreach(line IN LISTS lines)
        if(line MATCHES "^([^:]+:[^:]+: +)[A-Za-z]:")
          set(prefix "${CMAKE_MATCH_1}")
          string(FIND "\n${raw}" "\n${prefix}" pos)
          if(NOT pos EQUAL -1)
            set(CMAKE_CL_SHOWINCLUDES_PREFIX "${prefix}")
            break()
          endif()
        endif()
      endforeach()
    endif()
  endif()
  if(WIN32 AND EMACS_BUILD_CHEZ)
    # Match the static Chez kernel and its compression libraries.
    set(CMAKE_MSVC_RUNTIME_LIBRARY MultiThreadedDLL)
  endif()
endif()

if(CMAKE_SOURCE_DIR STREQUAL CMAKE_BINARY_DIR)
  message(FATAL_ERROR "Use an out-of-tree build, e.g. cmake -S . -B out")
endif()

set(emoji_data "${CMAKE_CURRENT_SOURCE_DIR}/admin/unidata")
set(tty_emoji "${CMAKE_CURRENT_BINARY_DIR}/ttyemoji.inc")
add_custom_command(OUTPUT "${tty_emoji}"
  COMMAND "${CMAKE_COMMAND}" "-DDATA=${emoji_data}" "-DOUTPUT=${tty_emoji}"
          -P "${CMAKE_CURRENT_SOURCE_DIR}/cmake/TTYEmoji.cmake"
  DEPENDS cmake/TTYEmoji.cmake "${emoji_data}/emoji-sequences.txt"
          "${emoji_data}/emoji-zwj-sequences.txt" "${emoji_data}/emoji-variation-sequences.txt"
  VERBATIM)

add_library(emacs_core STATIC src/core/vt-widths.inc "${tty_emoji}" src/core/ttyemoji.cpp
                              src/core/jank.cpp src/core/blake3.cpp src/core/newline.cpp src/core/utf16.cpp
                              src/core/snapshot.cpp src/core/buffer.cpp src/core/scene.cpp
                              src/core/damage.cpp src/core/raster.cpp src/core/markers.cpp
                              src/core/regions.cpp src/core/ttykey.cpp src/core/vt.cpp)
target_compile_features(emacs_core PUBLIC cxx_std_23)
set_target_properties(emacs_core PROPERTIES CXX_EXTENSIONS OFF POSITION_INDEPENDENT_CODE ON)
target_include_directories(emacs_core PUBLIC src/core PRIVATE "${CMAKE_CURRENT_BINARY_DIR}")

if(UNIX OR (WIN32 AND EMACS_BUILD_CHEZ))
  # Only the runtime is linked. The user selects a trusted grammar
  # directory at run time. No parser is needed for the Scheme scanner.
  option(EMACS_CHEZ_TREESITTER "Use an installed static Tree-sitter runtime" ON)
  if(EMACS_CHEZ_TREESITTER)
    find_path(CHEZ_TS_INCLUDE tree_sitter/api.h HINTS /opt/homebrew/include)
    if(WIN32)
      # A bare tree-sitter.lib can also be a DLL import library. Let
      # users specify that name explicitly for a known static archive.
      find_library(CHEZ_TS_LIBRARY NAMES tree-sitter-static.lib libtree-sitter-static.lib)
    else()
      find_library(CHEZ_TS_LIBRARY NAMES libtree-sitter.a HINTS /opt/homebrew/lib)
    endif()
    if(CHEZ_TS_INCLUDE AND CHEZ_TS_LIBRARY)
      set(chez_has_treesitter ON)
      message(STATUS "Rev Emacs Tree-sitter runtime: ${CHEZ_TS_LIBRARY}")
    endif()
  endif()
endif()

function(chez_tree_sitter target)
  if(chez_has_treesitter)
    target_compile_definitions(${target} PRIVATE CHEZ_TREESITTER)
    target_include_directories(${target} PRIVATE "${CHEZ_TS_INCLUDE}")
    target_link_libraries(${target} PRIVATE "${CHEZ_TS_LIBRARY}" ${CMAKE_DL_LIBS})
  endif()
endfunction()

if(UNIX)
  find_package(Iconv REQUIRED)
  find_package(ZLIB REQUIRED)
  set(chez_native_sources src/core/chez-server.cpp src/core/chez-codec.cpp src/core/chez-text.cpp src/core/chez-tty.cpp src/core/chez-tty-common.cpp src/core/chez-job.cpp
                          src/core/chez-terminal.cpp src/core/chez-syntax.cpp src/core/chez-actions.cpp
                          src/core/chez-regexp.cpp src/core/chez-diff.cpp)
  # A static engine keeps the app self-contained. Editor searches still
  # have the POSIX engine on systems that do not ship PCRE2 archives.
  option(EMACS_CHEZ_PCRE2 "Use PCRE2 for Emacs-style buffer searches" ON)
  if(EMACS_CHEZ_PCRE2)
    find_path(CHEZ_PCRE_INCLUDE pcre2.h HINTS /opt/homebrew/include)
    find_library(CHEZ_PCRE_LIBRARY NAMES libpcre2-8.a HINTS /opt/homebrew/lib)
    if(CHEZ_PCRE_INCLUDE AND CHEZ_PCRE_LIBRARY)
      set(chez_has_pcre ON)
    endif()
  endif()
  function(chez_syntax target)
    target_link_libraries(${target} PRIVATE Iconv::Iconv ZLIB::ZLIB)
    if(APPLE)
      target_link_libraries(${target} PRIVATE "-framework CoreFoundation")
    endif()
    if(chez_has_pcre)
      target_compile_definitions(${target} PRIVATE CHEZ_PCRE2)
      target_include_directories(${target} PRIVATE "${CHEZ_PCRE_INCLUDE}")
      target_link_libraries(${target} PRIVATE "${CHEZ_PCRE_LIBRARY}")
    endif()
    chez_tree_sitter(${target})
  endfunction()
  add_library(chez_text MODULE ${chez_native_sources})
  target_link_libraries(chez_text PRIVATE emacs_core)
  chez_syntax(chez_text)
  if(APPLE)
    enable_language(OBJC OBJCXX)
    add_library(chez_metal STATIC src/core/chez-metal.m src/core/chez-canvas.m src/nsmetal.m
                src/nsglyphatlas.m src/nsframescene.mm)
    set_target_properties(chez_metal PROPERTIES OBJCXX_STANDARD 23 OBJCXX_STANDARD_REQUIRED YES)
    target_compile_options(chez_metal PRIVATE -fobjc-arc)
    target_link_libraries(chez_metal PUBLIC emacs_core "-framework Cocoa"
      "-framework CoreText" "-framework IOSurface" "-framework QuartzCore" "-framework Metal" "-framework ImageIO")
    add_library(chez_cocoa MODULE src/core/chez-cocoa.m)
    target_link_libraries(chez_cocoa PRIVATE chez_metal)
    target_compile_options(chez_cocoa PRIVATE -fobjc-arc)
  endif()
  add_executable(emacs-remote lib-src/emacs-remote.cpp)
  target_link_libraries(emacs-remote PRIVATE emacs_core)
  target_compile_definitions(emacs-remote PRIVATE _FILE_OFFSET_BITS=64)
endif()

if(WIN32 AND EMACS_BUILD_CHEZ)
  if(NOT MSVC)
    message(FATAL_ERROR "The native Windows editor requires an MSVC-compatible toolchain.")
  endif()
  find_package(pcre2 CONFIG REQUIRED PATHS "${PROJECT_SOURCE_DIR}/out/deps/pcre2-install")
  set(chez_native_sources src/core/chez-codec.cpp src/core/chez-text.cpp src/core/chez-diff.cpp
    src/core/chez-regexp.cpp src/core/chez-syntax.cpp src/core/chez-win-files.cpp
    src/core/chez-win-tty.cpp src/core/chez-tty-common.cpp src/core/chez-job.cpp src/core/chez-terminal.cpp)
  set(chez_has_pcre ON)
endif()

add_executable(hexl lib-src/hexl.c)
target_compile_features(hexl PRIVATE c_std_11)
target_compile_definitions(hexl PRIVATE HEXL_STANDALONE)

include(CTest)
option(EMACS_CHEZ_SLOW_TEST_HOST "Allow slow startup in Chez integration tests" OFF)
function(chez_pty_timeout name seconds)
  # A source-only suite compiles all libraries on its first launch. Allow
  # for this on small builders without changing interactive key deadlines.
  if(EMACS_CHEZ_SLOW_TEST_HOST)
    if(name STREQUAL "core.chez-tty")
      set(seconds 3600)
    else()
      set(seconds 600)
    endif()
    set_property(TEST ${name} APPEND PROPERTY ENVIRONMENT "CHEZ_TEST_STARTUP_TIMEOUT=45")
  endif()
  set_tests_properties(${name} PROPERTIES TIMEOUT ${seconds})
endfunction()
set(EMACS_CHEZ_EXECUTABLE "" CACHE FILEPATH "Path to the Chez Scheme interpreter")
set(chez_default OFF)
if(WIN32 AND EMACS_BUILD_CHEZ AND NOT EMACS_CHEZ_EXECUTABLE AND NOT EMACS_CHEZ_MACHINE)
  # Match the source workarea from build.bat ta6nt /only /exe /MD.
  set(local_chez "${PROJECT_SOURCE_DIR}/out/deps/csv10.4.1/ta6nt/bin/ta6nt/scheme.exe")
  if(EXISTS "${local_chez}")
    set(EMACS_CHEZ_EXECUTABLE "${local_chez}" CACHE FILEPATH "Path to the Chez Scheme interpreter" FORCE)
  endif()
endif()
if(UNIX)
  set(local_chez "${PROJECT_SOURCE_DIR}/out/local/chezscheme/10.4.1/bin/chez")
  if(NOT EMACS_CHEZ_EXECUTABLE AND EXISTS "${local_chez}")
    set(EMACS_CHEZ_EXECUTABLE "${local_chez}")
  elseif(NOT EMACS_CHEZ_EXECUTABLE AND EMACS_BUILD_CHEZ)
    find_program(chez_on_path NAMES chez chezscheme)
    if(chez_on_path)
      set(EMACS_CHEZ_EXECUTABLE "${chez_on_path}")
    else()
      # A default Chez source install uses 'scheme'. Other interpreters
      # share this name, so require the corresponding development files.
      find_program(scheme_on_path NAMES scheme)
      if(scheme_on_path)
        file(REAL_PATH "${scheme_on_path}" scheme_binary)
        get_filename_component(scheme_machine "${scheme_binary}" DIRECTORY)
        if(EXISTS "${scheme_machine}/scheme.h" AND EXISTS "${scheme_machine}/libkernel.a"
            AND EXISTS "${scheme_machine}/scheme.boot")
          set(EMACS_CHEZ_EXECUTABLE "${scheme_on_path}")
        endif()
      endif()
    endif()
  endif()
  if(EMACS_CHEZ_EXECUTABLE)
    file(REAL_PATH "${EMACS_CHEZ_EXECUTABLE}" chez_path)
    get_filename_component(chez_dir "${chez_path}" DIRECTORY)
    if(EXISTS "${chez_dir}/libkernel.a" OR EMACS_CHEZ_MACHINE)
      set(chez_default ON)
    endif()
  endif()
endif()
option(EMACS_BUILD_CHEZ "Build the native Scheme editor" ${chez_default})
if(EMACS_BUILD_CHEZ)
  include(cmake/ChezEditor.cmake)
endif()
if(TARGET chez_text AND EMACS_CHEZ_EXECUTABLE)
  find_program(CHEZ_TEST_PYTHON python3)
  if(TARGET chez_cocoa AND CHEZ_TEST_PYTHON)
    add_custom_target(check-chez-package
      COMMAND "${CHEZ_TEST_PYTHON}" "${PROJECT_SOURCE_DIR}/test/core/chez-package.py"
        "${CMAKE_COMMAND}" "${EMACS_CHEZ_EXECUTABLE}"
      USES_TERMINAL VERBATIM)
    add_custom_target(package-chez-editor
      COMMAND "${CHEZ_TEST_PYTHON}" "${PROJECT_SOURCE_DIR}/scheme/package.py"
        "${EMACS_CHEZ_EXECUTABLE}" "$<TARGET_FILE:chez_text>" "$<TARGET_FILE:chez_cocoa>"
        "${CMAKE_CURRENT_BINARY_DIR}/ChezEditor.tar.gz"
      DEPENDS chez_text chez_cocoa VERBATIM)
  endif()
endif()
if(BUILD_TESTING)
  add_test(NAME core.vt-width-parity COMMAND "${CMAKE_COMMAND}"
    "-DINPUT=${PROJECT_SOURCE_DIR}/admin/unidata/terminal-widths.txt"
    "-DCHECK=${PROJECT_SOURCE_DIR}/src/core/vt-widths.inc"
    -P "${PROJECT_SOURCE_DIR}/cmake/VTWidths.cmake")
  add_test(NAME core.chez-boundary COMMAND "${CMAKE_COMMAND}"
    "-DROOT=${PROJECT_SOURCE_DIR}" -P "${PROJECT_SOURCE_DIR}/test/core/chez-boundary.cmake")
  if(TARGET chez_text AND EMACS_CHEZ_EXECUTABLE)
    add_test(NAME core.minibuffer COMMAND "${EMACS_CHEZ_EXECUTABLE}" --script
      "${PROJECT_SOURCE_DIR}/test/core/minibuffer.scm" "${PROJECT_SOURCE_DIR}/scheme")
    add_test(NAME core.chez-source COMMAND "${EMACS_CHEZ_EXECUTABLE}" --script
      "${PROJECT_SOURCE_DIR}/test/core/chez-source.scm" "$<TARGET_FILE:chez_text>"
      "${PROJECT_SOURCE_DIR}/scheme")
    add_test(NAME core.chez-grammar COMMAND "${EMACS_CHEZ_EXECUTABLE}" --script
      "${PROJECT_SOURCE_DIR}/test/core/chez-grammar.scm" "$<TARGET_FILE:chez_text>"
      "${PROJECT_SOURCE_DIR}/scheme")
    if(NOT chez_has_treesitter)
      set_property(TEST core.chez-grammar APPEND PROPERTY ENVIRONMENT "EMACS_TEST_GRAMMAR_DIR=")
    endif()
    add_test(NAME core.chez-changes COMMAND "${EMACS_CHEZ_EXECUTABLE}" --script
      "${PROJECT_SOURCE_DIR}/test/core/chez-changes.scm" "$<TARGET_FILE:chez_text>"
      "${PROJECT_SOURCE_DIR}/scheme")
    add_test(NAME core.chez-ranges COMMAND "${EMACS_CHEZ_EXECUTABLE}" --script
      "${PROJECT_SOURCE_DIR}/test/core/chez-ranges.scm" "$<TARGET_FILE:chez_text>")
    add_test(NAME core.chez-native COMMAND "${EMACS_CHEZ_EXECUTABLE}" --script
      "${PROJECT_SOURCE_DIR}/test/core/chez-native.scm" "$<TARGET_FILE:chez_text>"
      "${PROJECT_SOURCE_DIR}/scheme/init.scm")
    if(EMACS_CHEZ_SLOW_TEST_HOST)
      set_tests_properties(core.chez-native PROPERTIES TIMEOUT 90)
    else()
      set_tests_properties(core.chez-native PROPERTIES TIMEOUT 15)
    endif()
    if(TARGET chez_cocoa)
      foreach(probe scene-record glyph-atlas chez-metal chez-grid chez-mini chez-canvas)
        add_executable(${probe}_test EXCLUDE_FROM_ALL test/core/${probe}.m)
        target_include_directories(${probe}_test PRIVATE src)
        target_compile_options(${probe}_test PRIVATE -fobjc-arc)
        target_link_libraries(${probe}_test PRIVATE chez_metal)
      endforeach()
      add_custom_target(check-chez-metal
        COMMAND scene-record_test --check
        COMMAND glyph-atlas_test
        COMMAND chez-metal_test
        COMMAND chez-grid_test
        COMMAND chez-mini_test
        COMMAND chez-canvas_test
        DEPENDS scene-record_test glyph-atlas_test chez-metal_test chez-grid_test chez-mini_test chez-canvas_test
        USES_TERMINAL VERBATIM)
      add_library(chez_gui_probe MODULE EXCLUDE_FROM_ALL test/core/chez-gui.m)
      target_compile_options(chez_gui_probe PRIVATE -fobjc-arc)
      target_link_libraries(chez_gui_probe PRIVATE "-framework Cocoa")
      if(TARGET emacs)
        if(CHEZ_TEST_PYTHON)
          add_library(chez_input_probe MODULE EXCLUDE_FROM_ALL test/core/chez-input.m)
          target_include_directories(chez_input_probe PRIVATE src)
          target_compile_options(chez_input_probe PRIVATE -fobjc-arc)
          target_link_libraries(chez_input_probe PRIVATE "-framework Cocoa" "-framework QuartzCore")
          add_custom_target(check-emacs-input
            COMMAND "${CHEZ_TEST_PYTHON}" "${PROJECT_SOURCE_DIR}/test/core/cocoa-bench.py"
              "$<TARGET_FILE:emacs>" "$<TARGET_FILE:chez_input_probe>" "${chez_share}"
              --rounds 1 --pairs 8 --case cpp --case org --case motion-org --case scroll-org --case scroll-images
            DEPENDS chez_input_probe emacs USES_TERMINAL VERBATIM)
        endif()
        add_library(chez_ui_probe MODULE EXCLUDE_FROM_ALL test/core/chez-ui.m)
        target_compile_options(chez_ui_probe PRIVATE -fobjc-arc)
        target_link_libraries(chez_ui_probe PRIVATE "-framework Cocoa")
        if(CHEZ_TEST_PYTHON)
          add_custom_target(check-emacs-project
            COMMAND "${CHEZ_TEST_PYTHON}" "${PROJECT_SOURCE_DIR}/test/core/cocoa-project.py"
              "$<TARGET_FILE:emacs>" "$<TARGET_FILE:chez_ui_probe>" "${chez_share}"
            DEPENDS chez_ui_probe emacs USES_TERMINAL VERBATIM)
        endif()
        add_custom_target(check-emacs-ui
          COMMAND /bin/sh "${PROJECT_SOURCE_DIR}/test/core/chez-ui.sh"
            "$<TARGET_FILE:emacs>" "$<TARGET_FILE:chez_ui_probe>" "${chez_share}"
          DEPENDS chez_ui_probe emacs USES_TERMINAL VERBATIM)
        if(TARGET emacs-remote)
          add_library(chez_remote_ui_probe MODULE EXCLUDE_FROM_ALL test/core/chez-remote-ui.m)
          target_compile_options(chez_remote_ui_probe PRIVATE -fobjc-arc)
          target_link_libraries(chez_remote_ui_probe PRIVATE "-framework Cocoa")
          add_custom_target(check-emacs-remote-ui
            COMMAND /bin/sh "${PROJECT_SOURCE_DIR}/test/core/chez-remote-ui.sh"
              "$<TARGET_FILE:emacs>" "$<TARGET_FILE:chez_remote_ui_probe>" "${chez_share}" "$<TARGET_FILE:emacs-remote>"
            DEPENDS chez_remote_ui_probe emacs emacs-remote USES_TERMINAL VERBATIM)
        endif()
        add_custom_target(check-emacs-metal
          COMMAND "${CMAKE_COMMAND}" -E env EMACS_COCOA_METAL=verify CHEZ_VERIFY_METAL=1
            /bin/sh "${PROJECT_SOURCE_DIR}/test/core/chez-gui.sh"
            "$<TARGET_FILE:emacs>" "${PROJECT_SOURCE_DIR}"
            "$<TARGET_FILE:chez_gui_probe>" "@embedded" "${chez_share}/gui.scm"
          DEPENDS chez_gui_probe emacs USES_TERMINAL VERBATIM)
        add_custom_target(check-emacs-gui
          COMMAND /bin/sh "${PROJECT_SOURCE_DIR}/test/core/chez-gui.sh"
            "$<TARGET_FILE:emacs>" "${PROJECT_SOURCE_DIR}"
            "$<TARGET_FILE:chez_gui_probe>" "@embedded" "${chez_share}/gui.scm"
          DEPENDS chez_gui_probe emacs USES_TERMINAL VERBATIM)
      endif()
      add_custom_target(check-chez-gui
        COMMAND /bin/sh "${PROJECT_SOURCE_DIR}/test/core/chez-gui.sh"
          "${EMACS_CHEZ_EXECUTABLE}" "${PROJECT_SOURCE_DIR}"
          "$<TARGET_FILE:chez_gui_probe>" "$<TARGET_FILE:chez_text>"
        DEPENDS chez_gui_probe chez_text chez_cocoa USES_TERMINAL VERBATIM)
    endif()
    if(CHEZ_TEST_PYTHON)
      add_test(NAME core.chez-tty COMMAND "${CHEZ_TEST_PYTHON}"
        "${PROJECT_SOURCE_DIR}/test/core/chez-tty.py" "${EMACS_CHEZ_EXECUTABLE}"
        --script "${PROJECT_SOURCE_DIR}/scheme/tty.scm" "$<TARGET_FILE:chez_text>")
      add_test(NAME core.chez-coding COMMAND "${CHEZ_TEST_PYTHON}"
        "${PROJECT_SOURCE_DIR}/test/core/coding-workflow.py" "${EMACS_CHEZ_EXECUTABLE}"
        --script "${PROJECT_SOURCE_DIR}/scheme/tty.scm" "$<TARGET_FILE:chez_text>")
      if(NOT chez_has_treesitter)
        set_property(TEST core.chez-tty APPEND PROPERTY ENVIRONMENT "EMACS_TEST_GRAMMAR_DIR=")
      endif()
      # The source-only suite compiles its own temporary library tree on
      # first use and starts an independent interpreter for each session.
      # Keep two cold source builds from competing for the startup limit.
      set_tests_properties(core.chez-tty core.chez-coding PROPERTIES RESOURCE_LOCK chez-source)
      if(EMACS_CHEZ_SLOW_TEST_HOST)
        # Allow the library compiler to finish on heavily loaded hosts.
        # Warm launches and interactive input retain their own limits.
        set_property(TEST core.chez-tty core.chez-coding APPEND PROPERTY
          ENVIRONMENT "CHEZ_TEST_COMPILE_TIMEOUT=150")
      endif()
      chez_pty_timeout(core.chez-tty 240)
      chez_pty_timeout(core.chez-coding 90)
    endif()
  endif()
  if(TARGET emacs-remote)
    add_test(NAME tools.remote COMMAND "${CMAKE_COMMAND}"
      "-DREADER=$<TARGET_FILE:emacs-remote>" -P "${CMAKE_CURRENT_SOURCE_DIR}/test/core/remote.cmake")
    if(CMAKE_SYSTEM_NAME MATCHES "^(Darwin|Linux)$")
      add_executable(remote-live test/core/remote-live.cpp)
      target_link_libraries(remote-live PRIVATE emacs_core)
      add_dependencies(remote-live emacs-remote)
      add_test(NAME tools.remote-live COMMAND remote-live "$<TARGET_FILE:emacs-remote>")
      set_tests_properties(tools.remote-live PROPERTIES TIMEOUT 30)
    endif()
    set_tests_properties(tools.remote PROPERTIES TIMEOUT 15)
  endif()
  add_test(NAME tools.hexl COMMAND "${CMAKE_COMMAND}"
    "-DHEXL=$<TARGET_FILE:hexl>" -P "${CMAKE_CURRENT_SOURCE_DIR}/test/core/hexl.cmake")
  set_tests_properties(tools.hexl PROPERTIES TIMEOUT 15)
  add_executable(blake3_test test/core/blake3.cpp)
  target_link_libraries(blake3_test PRIVATE emacs_core)
  add_test(NAME core.blake3 COMMAND blake3_test)

  add_executable(jank_test test/core/jank.cpp)
  target_link_libraries(jank_test PRIVATE emacs_core)
  add_test(NAME core.jank COMMAND jank_test)

  add_executable(handles_test test/core/handles.cpp)
  target_link_libraries(handles_test PRIVATE emacs_core)
  add_test(NAME core.handles COMMAND handles_test)

  add_executable(regions_test test/core/regions.c)
  target_link_libraries(regions_test PRIVATE emacs_core)
  add_test(NAME core.regions COMMAND regions_test)

  add_executable(raster_test test/core/raster.c)
  target_link_libraries(raster_test PRIVATE emacs_core)
  add_test(NAME core.raster COMMAND raster_test)

  add_executable(damage_test test/core/damage.c)
  target_link_libraries(damage_test PRIVATE emacs_core)
  add_test(NAME core.damage COMMAND damage_test)
  add_executable(damage_bench EXCLUDE_FROM_ALL test/core/damage-bench.cpp)
  target_link_libraries(damage_bench PRIVATE emacs_core)

  add_executable(desktop_rows_test test/core/desktop-rows.cpp)
  target_link_libraries(desktop_rows_test PRIVATE emacs_core)
  add_test(NAME core.desktop-rows COMMAND desktop_rows_test)

  add_executable(ttyemoji_test test/core/ttyemoji.c)
  target_link_libraries(ttyemoji_test PRIVATE emacs_core)
  add_test(NAME core.ttyemoji COMMAND ttyemoji_test)
  add_executable(vt_test test/core/vt.cpp)
  target_link_libraries(vt_test PRIVATE emacs_core)
  add_test(NAME core.vt COMMAND vt_test)

  add_executable(ttykey_test test/core/ttykey.c)
  target_link_libraries(ttykey_test PRIVATE emacs_core)
  add_test(NAME core.ttykey COMMAND ttykey_test)

  add_executable(scene_test test/core/scene.c)
  target_link_libraries(scene_test PRIVATE emacs_core)
  add_test(NAME core.scene COMMAND scene_test)

  add_executable(scroll_test test/core/scroll.cpp)
  target_link_libraries(scroll_test PRIVATE emacs_core)
  add_test(NAME core.scroll COMMAND scroll_test)

  add_executable(utf16_test test/core/utf16.c)
  target_link_libraries(utf16_test PRIVATE emacs_core)
  add_test(NAME core.utf16 COMMAND utf16_test)

  find_package(Threads REQUIRED)
  add_executable(glyph_scene_test test/core/glyph-scene.cpp)
  target_link_libraries(glyph_scene_test PRIVATE emacs_core Threads::Threads)
  add_test(NAME core.glyph-scene COMMAND glyph_scene_test)

  add_executable(snapshot_readers_test test/core/snapshot-readers.cpp)
  target_link_libraries(snapshot_readers_test PRIVATE emacs_core Threads::Threads)
  add_test(NAME core.snapshot-readers COMMAND snapshot_readers_test)

  add_executable(buffer_test test/core/buffer.cpp)
  target_link_libraries(buffer_test PRIVATE emacs_core)
  add_test(NAME core.buffer COMMAND buffer_test)
  if(UNIX)
    add_executable(buffer_bench EXCLUDE_FROM_ALL test/core/buffer-bench.cpp)
    target_link_libraries(buffer_bench PRIVATE emacs_core)
    add_custom_target(benchmark-buffer
      COMMAND buffer_bench 1
      COMMAND buffer_bench 16
      COMMAND buffer_bench 100
      COMMAND buffer_bench 500
      DEPENDS buffer_bench USES_TERMINAL VERBATIM)
  endif()

  add_executable(snapshot_test test/core/snapshot.c)
  target_link_libraries(snapshot_test PRIVATE emacs_core)
  add_test(NAME core.snapshot COMMAND snapshot_test)

  add_executable(newline_test test/core/newline.c)
  target_link_libraries(newline_test PRIVATE emacs_core)
  add_test(NAME core.newline COMMAND newline_test)
endif()
