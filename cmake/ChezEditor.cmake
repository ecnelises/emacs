# SPDX-License-Identifier: GPL-3.0-or-later
# A matching kernel, header and boot files are required. The installed
# interpreter is a build input only, never a subprocess of the editor.
if(EMACS_CHEZ_EXECUTABLE)
  file(REAL_PATH "${EMACS_CHEZ_EXECUTABLE}" chez_binary)
  get_filename_component(chez_machine "${chez_binary}" DIRECTORY)
  get_filename_component(chez_machine_name "${chez_machine}" NAME)
  set(chez_source_boot "${chez_machine}/../../boot/${chez_machine_name}")
  # The source build keeps bin/<machine>/scheme separate from its
  # boot images on Unix too. Match this exact layout before precompiling.
  if(WIN32 OR (NOT EXISTS "${chez_machine}/libkernel.a"
      AND EXISTS "${chez_source_boot}/libkernel.a" AND EXISTS "${chez_source_boot}/scheme.boot"))
    file(REAL_PATH "${chez_source_boot}" chez_machine)
  endif()
elseif(NOT EMACS_CHEZ_MACHINE)
  message(FATAL_ERROR "Provide EMACS_CHEZ_EXECUTABLE or EMACS_CHEZ_MACHINE with a matching Chez kernel and boot images.")
endif()
set(EMACS_CHEZ_MACHINE "${chez_machine}" CACHE PATH "Chez directory with scheme.h and boot images")
set(machine "${EMACS_CHEZ_MACHINE}")
set(chez_boot chez.boot)
# Chez names the boot image after the installed interpreter. Upstream
# defaults to scheme, while some distributions install it as chez.
if(WIN32 OR (NOT EXISTS "${machine}/chez.boot" AND EXISTS "${machine}/scheme.boot"))
  set(chez_boot scheme.boot)
endif()
set(chez_inputs scheme.h petite.boot "${chez_boot}")
if(NOT WIN32)
  set(chez_zlib libz.a)
  set(chez_lz4 liblz4.a)
  if("${machine}" STREQUAL "${chez_machine}" AND EXISTS "${chez_source_boot}/libkernel.a")
    if(NOT EXISTS "${machine}/libz.a")
      set(chez_zlib ../../zlib/libz.a)
    endif()
    if(NOT EXISTS "${machine}/liblz4.a")
      set(chez_lz4 ../../lz4/lib/liblz4.a)
    endif()
  endif()
  list(APPEND chez_inputs libkernel.a "${chez_zlib}" "${chez_lz4}")
endif()
foreach(input IN LISTS chez_inputs)
  if(NOT EXISTS "${machine}/${input}")
    message(FATAL_ERROR "Missing ${machine}/${input}. Set EMACS_CHEZ_MACHINE to the matching Chez machine directory.")
  endif()
endforeach()

include("${CMAKE_CURRENT_LIST_DIR}/Version.cmake")
add_executable(emacs src/core/chez-main.cpp ${chez_native_sources})
add_dependencies(emacs rev-version)
target_include_directories(emacs PRIVATE "${machine}" "${CMAKE_CURRENT_BINARY_DIR}")
set_target_properties(emacs PROPERTIES OUTPUT_NAME revemacs ENABLE_EXPORTS ON CXX_EXTENSIONS OFF)
if(WIN32)
  enable_language(RC)
  # Keep the console subsystem so interactive shells wait for -nw.
  # The embedded policy prevents Explorer from allocating a console.
  target_sources(emacs PRIVATE src/core/chez-win-gui.cpp src/core/chez-win-draw.cpp
    src/core/chez-win-gui.rc src/core/revemacs.manifest)
  set(icon_dir "${PROJECT_SOURCE_DIR}/etc/images/icons/hicolor/scalable/apps")
  target_include_directories(emacs PRIVATE "$<$<COMPILE_LANGUAGE:RC>:${icon_dir}>")
  set_source_files_properties(src/core/chez-win-gui.rc PROPERTIES OBJECT_DEPENDS "${icon_dir}/revemacs.ico")
  # Chez build.bat <machine> /exe /MD emits the static kernel and its
  # compression libraries in the workarea, with the shared MSVC CRT.
  file(STRINGS "${machine}/scheme.h" chez_version REGEX "^#define VERSION ")
  string(REGEX MATCH "[0-9]+\\.[0-9]+\\.[0-9]+" chez_version "${chez_version}")
  string(REPLACE "." "" chez_version "${chez_version}")
  set(chez_kernel "${machine}/csv${chez_version}.lib")
  set(chez_zlib "${machine}/../../zlibmds")
  set(chez_lz4 "${machine}/../../lz4mds/lib/liblz4.lib")
  foreach(input IN ITEMS "${chez_kernel}" "${chez_zlib}/zlib.lib" "${chez_zlib}/zlib.h" "${chez_lz4}")
    if(NOT EXISTS "${input}")
      message(FATAL_ERROR "Missing ${input}. Build Chez with build.bat <machine> /exe /MD.")
    endif()
  endforeach()
  set_target_properties(emacs PROPERTIES WINDOWS_EXPORT_ALL_SYMBOLS ON)
  target_compile_definitions(emacs PRIVATE SCHEME_STATIC=1 CHEZ_PCRE2 NOMINMAX WIN32_LEAN_AND_MEAN UNICODE _UNICODE
    _WIN32_WINNT=0x0A00)
  target_include_directories(emacs PRIVATE "${chez_zlib}")
  chez_tree_sitter(emacs)
  target_link_options(emacs PRIVATE /STACK:16777216)
  target_link_libraries(emacs PRIVATE emacs_core pcre2::pcre2-8-static
    "${chez_kernel}" "${chez_zlib}/zlib.lib" "${chez_lz4}" rpcrt4 ole32 advapi32 user32
    bcrypt comctl32 d2d1 dwrite imm32 shell32 windowscodecs)
else()
  add_executable(emacsclient lib-src/rev-emacsclient.cpp)
  add_dependencies(emacsclient rev-version)
  target_include_directories(emacsclient PRIVATE "${CMAKE_CURRENT_BINARY_DIR}")
  target_link_libraries(emacsclient PRIVATE emacs_core)
  add_dependencies(emacs emacsclient)
  chez_syntax(emacs)
  target_link_libraries(emacs PRIVATE "${machine}/libkernel.a"
    "${machine}/${chez_lz4}" "${machine}/${chez_zlib}" ${CMAKE_DL_LIBS})
endif()
if(APPLE)
  target_sources(emacs PRIVATE src/core/chez-cocoa.m)
  target_compile_options(emacs PRIVATE "$<$<COMPILE_LANGUAGE:OBJC>:-fobjc-arc>")
  target_link_options(emacs PRIVATE -Wl,-export_dynamic)
  target_link_libraries(emacs PRIVATE chez_metal iconv ncurses)
elseif(UNIX)
  find_package(Threads REQUIRED)
  target_link_libraries(emacs PRIVATE emacs_core Threads::Threads ncurses m)
  option(EMACS_CHEZ_GTK "Include GTK window support when available" ON)
  if(EMACS_CHEZ_GTK)
    find_package(PkgConfig QUIET)
    if(PkgConfig_FOUND)
      pkg_check_modules(GTK3 QUIET IMPORTED_TARGET gtk+-3.0>=3.24)
    endif()
    if(TARGET PkgConfig::GTK3)
      target_sources(emacs PRIVATE src/core/chez-gtk.cpp src/core/chez-gtk-draw.cpp)
      target_compile_definitions(emacs PRIVATE CHEZ_GTK)
      target_link_libraries(emacs PRIVATE PkgConfig::GTK3)
      foreach(size IN ITEMS 16 24 32 48 64 128 256)
        set(icon_dir "icons/hicolor/${size}x${size}/apps")
        configure_file("etc/images/${icon_dir}/revemacs.png"
          "${CMAKE_CURRENT_BINARY_DIR}/share/${icon_dir}/revemacs.png" COPYONLY)
        install(FILES "etc/images/${icon_dir}/revemacs.png" DESTINATION "share/${icon_dir}")
      endforeach()
      install(FILES etc/revemacs.desktop DESTINATION share/applications)
      message(STATUS "Rev Emacs window system: GTK ${GTK3_VERSION}")
    else()
      message(STATUS "GTK 3.24 development files not found. Building the terminal editor.")
    endif()
  endif()
endif()

set(chez_share "${CMAKE_CURRENT_BINARY_DIR}/share/chez-emacs")
configure_file("${machine}/petite.boot" "${chez_share}/petite.boot" COPYONLY)
configure_file("${machine}/${chez_boot}" "${chez_share}/chez.boot" COPYONLY)
file(GLOB libraries CONFIGURE_DEPENDS RELATIVE "${PROJECT_SOURCE_DIR}/scheme"
  "${PROJECT_SOURCE_DIR}/scheme/cf/*.scm")
set(chez_resources org-tex.py org-odf.py ssh-file.py codex-socket.py agent-http.py babel-python.py babel-ruby.rb
  evaluate.scm native.scm mcp.scm attach.scm init.scm DAILY.md WORKBENCH.md
  KEYS.md GNU-KEYS.md EDITOR-COMPARISON.md EVIL.md EXTENSIONS.md
  review.scm todo-notes.scm imenu-list.scm nxml-tools.scm EDITING-NOTES.md METAL.md WEB.md
  REMOTE.md REMOTE-BENCH.md ORG.md)
set(chez_frontends tty.scm)
if(APPLE)
  list(APPEND chez_frontends gui.scm)
elseif(WIN32 OR TARGET PkgConfig::GTK3)
  list(APPEND chez_frontends desktop-gui.scm)
endif()
list(APPEND chez_resources ${chez_frontends})
foreach(source IN LISTS chez_resources libraries)
  configure_file("scheme/${source}" "${chez_share}/${source}" COPYONLY)
endforeach()
# Compile the interactive scripts against the exact bindings in editor.fasl.
# Profiles still load from source on every startup and reload.
option(EMACS_CHEZ_PRECOMPILE "Precompile embedded Scheme libraries and front ends" ON)
set(chez_objects editor.fasl)
foreach(source IN LISTS chez_frontends)
  get_filename_component(name "${source}" NAME_WE)
  list(APPEND chez_objects "${name}.fasl")
endforeach()
list(TRANSFORM chez_objects PREPEND "${chez_share}/" OUTPUT_VARIABLE chez_cache)
if(EMACS_CHEZ_PRECOMPILE AND EMACS_CHEZ_EXECUTABLE AND NOT CMAKE_CROSSCOMPILING
    AND "${chez_machine}" STREQUAL "${machine}")
  set(chez_stage "${CMAKE_CURRENT_BINARY_DIR}/chez-libraries")
  configure_file(scheme/compile.scm "${chez_stage}/compile.scm" COPYONLY)
  set(staged_libraries)
  foreach(source IN LISTS libraries chez_frontends)
    configure_file("scheme/${source}" "${chez_stage}/${source}" COPYONLY)
    list(APPEND staged_libraries "${chez_stage}/${source}")
  endforeach()
  add_custom_command(OUTPUT ${chez_cache}
    COMMAND "${chez_binary}" --script compile.scm ${libraries} ${chez_frontends}
    COMMAND "${CMAKE_COMMAND}" -E copy ${chez_objects} "${chez_share}"
    WORKING_DIRECTORY "${chez_stage}"
    DEPENDS "${chez_binary}" "${machine}/${chez_boot}" "${chez_stage}/compile.scm" ${staged_libraries}
    VERBATIM)
  add_custom_target(chez-libraries DEPENDS ${chez_cache})
  add_dependencies(emacs chez-libraries)
else()
  file(REMOVE ${chez_cache})
endif()
configure_file(COPYING "${chez_share}/COPYING" COPYONLY)
if(chez_has_treesitter)
  configure_file(scheme/TREE-SITTER-LICENSE "${chez_share}/TREE-SITTER-LICENSE" COPYONLY)
  list(APPEND chez_resources TREE-SITTER-LICENSE)
else()
  file(REMOVE "${chez_share}/TREE-SITTER-LICENSE")
endif()
if(chez_has_pcre)
  configure_file(scheme/PCRE2-LICENCE.md "${chez_share}/PCRE2-LICENCE.md" COPYONLY)
  list(APPEND chez_resources PCRE2-LICENCE.md)
else()
  file(REMOVE "${chez_share}/PCRE2-LICENCE.md")
endif()
set(EMACS_CHEZ_NOTICES "" CACHE PATH "Directory containing the matching Chez LICENSE and NOTICE")
if(NOT EMACS_CHEZ_NOTICES)
  file(REAL_PATH "${machine}/../../.." EMACS_CHEZ_NOTICES)
endif()
set(chez_has_notices ON)
foreach(notice LICENSE NOTICE)
  if(EXISTS "${EMACS_CHEZ_NOTICES}/${notice}")
    configure_file("${EMACS_CHEZ_NOTICES}/${notice}" "${chez_share}/Chez-${notice}" COPYONLY)
    install(FILES "${chez_share}/Chez-${notice}" DESTINATION share/chez-emacs)
  else()
    set(chez_has_notices OFF)
  endif()
endforeach()
if(NOT chez_has_notices)
  message(STATUS "To include the Chez license and notice in packages, set EMACS_CHEZ_NOTICES to its source directory.")
endif()
install(TARGETS emacs RUNTIME DESTINATION bin)
if(TARGET emacsclient)
  install(TARGETS emacsclient RUNTIME DESTINATION bin)
endif()
# Install the current manifest only. A reused build tree can contain
# libraries from a previous checkout or an older optional profile.
foreach(source IN LISTS chez_resources ITEMS COPYING petite.boot chez.boot)
  install(FILES "${chez_share}/${source}" DESTINATION share/chez-emacs)
endforeach()
foreach(source IN LISTS libraries)
  install(FILES "${chez_share}/${source}" DESTINATION share/chez-emacs/cf)
endforeach()
install(FILES ${chez_cache} DESTINATION share/chez-emacs OPTIONAL)
add_custom_target(daily-editor ALL DEPENDS emacs)

# Package the install manifest in a clean staging directory. In-place
# builds can still contain a launcher or scripts from a previous layout.
if(NOT APPLE)
  set(CPACK_PACKAGE_NAME "RevEmacs")
  set(CPACK_PACKAGE_VERSION "${product}")
  set(CPACK_RESOURCE_FILE_LICENSE "${PROJECT_SOURCE_DIR}/COPYING")
  set(CPACK_PACKAGE_DESCRIPTION_SUMMARY "Rev Emacs text editor with Chez Scheme")
  if(WIN32)
    set(CPACK_GENERATOR ZIP)
  else()
    set(CPACK_GENERATOR TGZ)
  endif()
  string(TOLOWER "${CMAKE_SYSTEM_PROCESSOR}" package_arch)
  if(package_arch STREQUAL "amd64")
    set(package_arch x86_64)
  endif()
  set(CPACK_PACKAGE_FILE_NAME "${CPACK_PACKAGE_NAME}-${CPACK_PACKAGE_VERSION}-${CMAKE_SYSTEM_NAME}-${package_arch}")
  include(CPack)
endif()

if(BUILD_TESTING)
  add_test(NAME core.editor-startup COMMAND "${CMAKE_COMMAND}"
    "-DEDITOR=$<TARGET_FILE:emacs>" -P "${PROJECT_SOURCE_DIR}/test/core/chez-startup.cmake")
  set_tests_properties(core.editor-startup PROPERTIES TIMEOUT 90)
  add_test(NAME core.pane-layout COMMAND "$<TARGET_FILE:emacs>" --script
    "${PROJECT_SOURCE_DIR}/test/core/pane-layout.scm" "${chez_share}")
  set_tests_properties(core.pane-layout PROPERTIES TIMEOUT 30)
  foreach(probe script-job build-jobs term-job package-jobs)
    add_test(NAME core.${probe} COMMAND "$<TARGET_FILE:emacs>" --script
      "${PROJECT_SOURCE_DIR}/test/core/${probe}.scm" "${chez_share}" "$<TARGET_FILE:emacs>")
  endforeach()
  set_tests_properties(core.script-job core.term-job PROPERTIES TIMEOUT 30)
  set_tests_properties(core.build-jobs core.package-jobs PROPERTIES TIMEOUT 60)
  foreach(probe mode-editing clang-format eldoc flymake project-tools local-packages xml-elements)
    add_test(NAME core.${probe} COMMAND "$<TARGET_FILE:emacs>" --script
      "${PROJECT_SOURCE_DIR}/test/core/${probe}.scm" "${chez_share}")
    set_tests_properties(core.${probe} PROPERTIES TIMEOUT 30)
  endforeach()
  find_program(chez_test_git NAMES git)
  if(chez_test_git)
    add_test(NAME core.git-worktree COMMAND "${CMAKE_COMMAND}"
      "-DEDITOR=$<TARGET_FILE:emacs>" "-DSHARE=${chez_share}" "-DGIT=${chez_test_git}"
      -P "${PROJECT_SOURCE_DIR}/test/core/git-worktree.cmake")
    set_tests_properties(core.git-worktree PROPERTIES TIMEOUT 60)
  endif()
  foreach(probe recover-file save-interrupt save-failures rename-batch)
    add_test(NAME core.${probe} COMMAND "${CMAKE_COMMAND}"
      "-DEDITOR=$<TARGET_FILE:emacs>" "-DSHARE=${chez_share}" "-DPROBE=${probe}"
      -P "${PROJECT_SOURCE_DIR}/test/core/recovery-processes.cmake")
    set_tests_properties(core.${probe} PROPERTIES TIMEOUT 60)
  endforeach()
endif()

if(BUILD_TESTING AND WIN32)
  add_library(windows-save-probe MODULE test/core/windows-save-probe.cpp test/core/windows-save-probe.def)
  target_compile_features(windows-save-probe PRIVATE cxx_std_23)
  target_include_directories(windows-save-probe PRIVATE "${chez_zlib}")
  target_compile_definitions(windows-save-probe PRIVATE NOMINMAX WIN32_LEAN_AND_MEAN UNICODE _UNICODE
    _WIN32_WINNT=0x0A00)
  target_link_libraries(windows-save-probe PRIVATE emacs_core "${chez_zlib}/zlib.lib" rpcrt4 advapi32 bcrypt user32)
  add_test(NAME core.windows-save-quota COMMAND "${CMAKE_COMMAND}"
    "-DEDITOR=$<TARGET_FILE:emacs>" "-DSHARE=${chez_share}" -DPROBE=save-failures
    "-DSAVE_PROBE=$<TARGET_FILE:windows-save-probe>"
    -P "${PROJECT_SOURCE_DIR}/test/core/recovery-processes.cmake")
  set_tests_properties(core.windows-save-quota PROPERTIES TIMEOUT 60)
  add_test(NAME core.minibuffer COMMAND "$<TARGET_FILE:emacs>" --script
    "${PROJECT_SOURCE_DIR}/test/core/minibuffer.scm" "${PROJECT_SOURCE_DIR}/scheme")
  # The embedded runtime exports the same entry points as chez_text.
  foreach(probe source grammar changes ranges)
    add_test(NAME core.chez-${probe} COMMAND "$<TARGET_FILE:emacs>" --script
      "${PROJECT_SOURCE_DIR}/test/core/chez-${probe}.scm" @embedded "${PROJECT_SOURCE_DIR}/scheme")
  endforeach()
  if(NOT chez_has_treesitter)
    set_tests_properties(core.chez-grammar PROPERTIES ENVIRONMENT "EMACS_TEST_GRAMMAR_DIR=")
  endif()
  add_test(NAME core.chez-native COMMAND "$<TARGET_FILE:emacs>" --script
    "${PROJECT_SOURCE_DIR}/test/core/chez-native.scm" @embedded "${PROJECT_SOURCE_DIR}/scheme/init.scm")
  set_tests_properties(core.chez-native PROPERTIES TIMEOUT 60)
  add_executable(windows-tty-test test/core/windows-tty.cpp)
  target_compile_features(windows-tty-test PRIVATE cxx_std_23)
  target_include_directories(windows-tty-test PRIVATE src/core)
  target_compile_definitions(windows-tty-test PRIVATE NOMINMAX WIN32_LEAN_AND_MEAN _WIN32_WINNT=0x0A00)
  target_link_libraries(windows-tty-test PRIVATE rpcrt4)
  add_test(NAME core.windows-editor COMMAND "${CMAKE_COMMAND}"
    "-DEDITOR=$<TARGET_FILE:emacs>" "-DSHARE=${chez_share}"
    "-DSCRIPT=${PROJECT_SOURCE_DIR}/test/core/windows.scm"
    "-DTTY_TEST=$<TARGET_FILE:windows-tty-test>"
    -P "${PROJECT_SOURCE_DIR}/test/core/windows.cmake")
  set_tests_properties(core.windows-editor PROPERTIES TIMEOUT 45)

  add_executable(windows-gui-test test/core/windows-gui.cpp)
  target_compile_features(windows-gui-test PRIVATE cxx_std_23)
  target_include_directories(windows-gui-test PRIVATE src/core)
  target_compile_definitions(windows-gui-test PRIVATE NOMINMAX WIN32_LEAN_AND_MEAN _WIN32_WINNT=0x0A00)
  add_executable(windows-motion-test test/core/windows-motion.cpp src/core/chez-win-draw.cpp)
  target_compile_features(windows-motion-test PRIVATE cxx_std_23)
  target_include_directories(windows-motion-test PRIVATE src/core)
  target_compile_definitions(windows-motion-test PRIVATE NOMINMAX WIN32_LEAN_AND_MEAN _WIN32_WINNT=0x0A00)
  target_link_libraries(windows-motion-test PRIVATE d2d1 dwrite windowscodecs)
  add_test(NAME core.windows-motion COMMAND windows-motion-test)
  add_test(NAME core.windows-gui COMMAND "${CMAKE_COMMAND}"
    "-DEDITOR=$<TARGET_FILE:emacs>" "-DPROBE=$<TARGET_FILE:windows-gui-test>"
    -P "${PROJECT_SOURCE_DIR}/test/core/windows-gui.cmake")
  add_test(NAME core.windows-window COMMAND "${CMAKE_COMMAND}" -DWINDOW_TEST=ON
    "-DEDITOR=$<TARGET_FILE:emacs>" "-DPROBE=$<TARGET_FILE:windows-gui-test>"
    -P "${PROJECT_SOURCE_DIR}/test/core/windows-gui.cmake")
  add_test(NAME core.windows-project COMMAND "${CMAKE_COMMAND}" -DPROJECT_PICKER=ON
    "-DEDITOR=$<TARGET_FILE:emacs>" "-DPROBE=$<TARGET_FILE:windows-gui-test>"
    -P "${PROJECT_SOURCE_DIR}/test/core/windows-gui.cmake")
  add_test(NAME core.windows-gutters COMMAND "$<TARGET_FILE:emacs>" --script
    "${PROJECT_SOURCE_DIR}/test/core/desktop-rows.scm" --check)
  add_test(NAME core.windows-picker COMMAND "$<TARGET_FILE:windows-gui-test>"
    "$<TARGET_FILE:emacs>" "${PROJECT_SOURCE_DIR}/test/core/desktop-picker.scm" --picker "${chez_share}")
  set_tests_properties(core.windows-gui core.windows-gutters core.windows-project core.windows-picker
    core.windows-window core.windows-motion
    PROPERTIES RESOURCE_LOCK windows-display TIMEOUT 45)
endif()

if(BUILD_TESTING AND UNIX)
  find_program(CHEZ_TEST_PYTHON python3)
  if(CHEZ_TEST_PYTHON)
    if(TARGET PkgConfig::GTK3)
      find_program(CHEZ_XVFB_RUN xvfb-run)
      find_program(CHEZ_XDOTOOL xdotool)
      find_program(CHEZ_XAUTH xauth)
      if(CHEZ_XVFB_RUN AND CHEZ_XDOTOOL AND CHEZ_XAUTH)
        # Keep the display alive between xdotool polls while GTK starts.
        # Without -noreset the last probe disconnecting can reset Xvfb.
        set(gtk_display "${CHEZ_XVFB_RUN}" -a -s "-screen 0 1280x1024x24 -noreset")
        add_test(NAME core.gtk-gutters COMMAND ${gtk_display} "$<TARGET_FILE:emacs>"
          --script "${PROJECT_SOURCE_DIR}/test/core/desktop-rows.scm" --check)
        set_tests_properties(core.gtk-gutters PROPERTIES RESOURCE_LOCK gtk-display TIMEOUT 45)
        foreach(scenario gtk-gui-startup gtk-gui gtk-gui-workbench gtk-gui-project gtk-gui-picker)
          add_test(NAME core.${scenario} COMMAND ${gtk_display} "${CHEZ_TEST_PYTHON}"
            "${PROJECT_SOURCE_DIR}/test/core/gtk-gui.py" --embedded "$<TARGET_FILE:emacs>"
            "${chez_share}" "${CHEZ_XDOTOOL}" "${scenario}")
          set_tests_properties(core.${scenario} PROPERTIES RESOURCE_LOCK gtk-display)
          chez_pty_timeout(core.${scenario} 60)
        endforeach()
      endif()
    endif()
    add_test(NAME core.positions COMMAND "${CHEZ_TEST_PYTHON}"
      "${PROJECT_SOURCE_DIR}/test/core/positions.py" "$<TARGET_FILE:chez_text>")
    add_test(NAME core.changes COMMAND "${CHEZ_TEST_PYTHON}"
      "${PROJECT_SOURCE_DIR}/test/core/changes.py" "$<TARGET_FILE:chez_text>")
    add_test(NAME core.staged-save COMMAND "${CHEZ_TEST_PYTHON}"
      "${PROJECT_SOURCE_DIR}/test/core/staged-save.py" "$<TARGET_FILE:chez_text>")
    add_test(NAME core.emacs COMMAND "${CHEZ_TEST_PYTHON}"
      "${PROJECT_SOURCE_DIR}/test/core/chez-tty.py" --embedded "$<TARGET_FILE:emacs>" "${chez_share}")
    chez_pty_timeout(core.emacs 90)
    function(chez_workflow name script)
      add_test(NAME core.${name} COMMAND "${CHEZ_TEST_PYTHON}"
        "${PROJECT_SOURCE_DIR}/test/core/${script}-workflow.py" ${ARGN} "$<TARGET_FILE:emacs>" "${chez_share}")
      chez_pty_timeout(core.${name} 60)
    endfunction()
    chez_workflow(version version --embedded)
    chez_workflow(services service)
    chez_workflow(palette palette)
    chez_workflow(profile profile)
    chez_workflow(actions action --embedded)
    chez_workflow(git git --embedded)
    chez_workflow(git-review git-review --embedded)
    chez_workflow(git-rebase git-rebase --embedded)
    chez_workflow(language language --embedded)
    if(APPLE)
      add_custom_target(check-emacs-swift
        COMMAND "${CMAKE_COMMAND}" -E env EMACS_TEST_SWIFT=1 "${CHEZ_TEST_PYTHON}"
          "${PROJECT_SOURCE_DIR}/test/core/build-workflow.py" --embedded "$<TARGET_FILE:emacs>" "${chez_share}"
        COMMAND "${CHEZ_TEST_PYTHON}" "${PROJECT_SOURCE_DIR}/test/core/swift-workflow.py"
          --embedded "$<TARGET_FILE:emacs>" "${chez_share}"
        DEPENDS emacs USES_TERMINAL VERBATIM)
    endif()
    chez_workflow(completion completion --embedded)
    chez_workflow(consult consult --embedded)
    chez_workflow(code-actions code-actions --embedded)
    chez_workflow(debug debug --embedded)
    add_custom_target(check-emacs-debug
      COMMAND "${CMAKE_COMMAND}" -E env REV_TEST_LLDB=1 "${CHEZ_TEST_PYTHON}"
        "${PROJECT_SOURCE_DIR}/test/core/debug-workflow.py" --embedded "$<TARGET_FILE:emacs>" "${chez_share}"
      DEPENDS emacs USES_TERMINAL VERBATIM)
    chez_workflow(coding coding --embedded)
    chez_workflow(motion motion --embedded)
    chez_workflow(smerge smerge --embedded)
    chez_workflow(ediff ediff --embedded)
    chez_workflow(org org --embedded)
    chez_workflow(org-archive org-archive --embedded)
    chez_workflow(org-lifecycle org-lifecycle --embedded)
    chez_workflow(org-list org-list --embedded)
    chez_workflow(org-clock org-clock --embedded)
    chez_workflow(org-timer org-timer --embedded)
    chez_workflow(org-columns org-columns --embedded)
    chez_workflow(org-sparse org-sparse --embedded)
    chez_workflow(org-subtree org-subtree --embedded)
    chez_workflow(org-element org-element --embedded)
    chez_workflow(org-calendar org-calendar --embedded)
    chez_workflow(org-icalendar org-icalendar --embedded)
    chez_workflow(org-attach org-attach --embedded)
    chez_workflow(org-options org-options --embedded)
    chez_workflow(org-table org-table --embedded)
    chez_workflow(org-field org-field --embedded)
    chez_workflow(org-babel org-babel --embedded)
    chez_workflow(org-tangle org-tangle --embedded)
    chez_workflow(org-source org-source --embedded)
    chez_workflow(org-inline-babel org-inline-babel --embedded)
    chez_workflow(org-lob org-lob --embedded)
    chez_workflow(org-session org-session --embedded)
    chez_workflow(org-indent org-indent --embedded)
    chez_workflow(org-lines org-lines --embedded)
    chez_workflow(org-typing org-typing --embedded)
    chez_workflow(org-speed org-speed --embedded)
    chez_workflow(org-cite org-cite --embedded)
    chez_workflow(org-export org-export --embedded)
    chez_workflow(org-odt org-odt --embedded)
    chez_workflow(org-parity org-parity --embedded)
    chez_workflow(org-time org-time --embedded)
    chez_workflow(org-links org-links --embedded)
    chez_workflow(org-backlinks org-backlinks --embedded)
    chez_workflow(org-sort org-sort --embedded)
    chez_workflow(org-capture org-capture --embedded)
    chez_workflow(org-agenda org-agenda --embedded)
    chez_workflow(org-agenda-edit org-agenda-edit --embedded)
    chez_workflow(semantic semantic --embedded)
    chez_workflow(evaluate evaluate --embedded)
    chez_workflow(inferior inferior --embedded)
    chez_workflow(codex codex --embedded)
    chez_workflow(codex-socket codex-socket --embedded)
    chez_workflow(agent agent --embedded)
    chez_workflow(agent-http agent-http --embedded)
    chez_workflow(agent-runtime agent-runtime --embedded)
    chez_workflow(agent-context agent-context --embedded)
    chez_workflow(ssh ssh --embedded)
    chez_workflow(navigation navigation --embedded)
    chez_workflow(term-buffer term-buffer --embedded)
    add_test(NAME core.mcp COMMAND "${CHEZ_TEST_PYTHON}"
      "${PROJECT_SOURCE_DIR}/test/core/mcp-workflow.py" "$<TARGET_FILE:emacs>")
    add_test(NAME core.protocol COMMAND "${CHEZ_TEST_PYTHON}"
      "${PROJECT_SOURCE_DIR}/test/core/protocol-workflow.py" "$<TARGET_FILE:emacs>")
    add_test(NAME core.attach COMMAND "${CHEZ_TEST_PYTHON}"
      "${PROJECT_SOURCE_DIR}/test/core/attach-workflow.py" "$<TARGET_FILE:emacs>")
    chez_workflow(special special --embedded)
    chez_workflow(extensions extensions --embedded)
    chez_workflow(customize customize --embedded)
    chez_workflow(tutorial tutorial --embedded)
    chez_workflow(text-properties text-properties --embedded)
    chez_workflow(advice advice --embedded)
    chez_workflow(scopes scopes --embedded)
    chez_workflow(packages packages --embedded)
    chez_workflow(proposal proposal --embedded)
    chez_workflow(revemacs revemacs --embedded)
    chez_workflow(display display --embedded)
    chez_workflow(hi-lock hi-lock --embedded)
    chez_workflow(show-paren show-paren --embedded)
    chez_workflow(comment comment --embedded)
    chez_workflow(buffers buffers --embedded)
    chez_workflow(uniquify uniquify --embedded)
    chez_workflow(new-buffer new-buffer --embedded)
    chez_workflow(project project --embedded)
    chez_workflow(xref xref --embedded)
    chez_workflow(imenu imenu --embedded)
    chez_workflow(nxml nxml --embedded)
    chez_workflow(which-func which-func --embedded)
    chez_workflow(eldoc-echo eldoc --embedded)
    chez_workflow(build build --embedded)
    chez_workflow(dune dune --embedded)
    chez_workflow(scribble scribble --embedded)
    chez_workflow(document-fold document-fold --embedded)
    chez_workflow(markdown markdown --embedded)
    chez_workflow(markdown-fill markdown-fill --embedded)
    chez_workflow(markdown-links markdown-links --embedded)
    chez_workflow(markdown-source markdown-source --embedded)
    chez_workflow(markdown-table markdown-table --embedded)
    chez_workflow(browse-url browse-url --embedded)
    chez_workflow(scripts scripts --embedded)
    chez_workflow(commands commands --embedded)
    chez_workflow(mouse mouse --embedded)
    chez_workflow(editing editing --embedded)
    chez_workflow(evil evil --embedded)
    # Each upstream case starts a fresh editor to isolate modal state.
    chez_pty_timeout(core.evil 180)
    chez_workflow(electric electric --embedded)
    chez_workflow(whitespace whitespace --embedded)
    chez_workflow(registers registers --embedded)
    chez_workflow(kmacro kmacro --embedded)
    chez_workflow(dabbrev dabbrev --embedded)
    chez_workflow(regexp regexp --embedded)
    chez_workflow(structure structure --embedded)
    chez_workflow(files files --embedded)
    chez_workflow(desktops desktop --embedded)
    chez_workflow(indirect indirect --embedded)
    chez_workflow(info info --embedded)
    chez_workflow(server server --embedded)
    if(TARGET emacs-remote)
      function(chez_remote_workflow name script)
        add_test(NAME core.${name} COMMAND "${CHEZ_TEST_PYTHON}"
          "${PROJECT_SOURCE_DIR}/test/core/${script}-workflow.py" --embedded
          "$<TARGET_FILE:emacs>" "${chez_share}" "$<TARGET_FILE:emacs-remote>")
        chez_pty_timeout(core.${name} 90)
      endfunction()
      chez_remote_workflow(remote-editor remote)
      chez_remote_workflow(remote-code remote-code)
      if(APPLE OR CMAKE_SYSTEM_NAME STREQUAL "Linux")
        # Explicit opt-in. This starts a single local OpenSSH session.
        add_custom_target(check-emacs-openssh
          COMMAND "${CHEZ_TEST_PYTHON}" "${PROJECT_SOURCE_DIR}/test/core/openssh-workflow.py"
            --embedded "$<TARGET_FILE:emacs>" "${chez_share}" "$<TARGET_FILE:emacs-remote>"
          DEPENDS emacs emacs-remote USES_TERMINAL VERBATIM)
        add_custom_target(check-emacs-openssh-project
          COMMAND "${CHEZ_TEST_PYTHON}" "${PROJECT_SOURCE_DIR}/test/core/openssh-workflow.py"
            --project "$<TARGET_FILE:emacs>" "${chez_share}" "$<TARGET_FILE:emacs-remote>"
          DEPENDS emacs emacs-remote USES_TERMINAL VERBATIM)
      endif()
    endif()
    if(NOT chez_has_treesitter)
      set_property(TEST core.emacs APPEND PROPERTY ENVIRONMENT "EMACS_TEST_GRAMMAR_DIR=")
    endif()
  endif()
endif()

if(APPLE)
  find_program(CHEZ_BUNDLE_PYTHON python3)
  if(CHEZ_BUNDLE_PYTHON)
    set(bundle_icon "${PROJECT_SOURCE_DIR}/nextstep/Cocoa/RevEmacs.icns")
    if(EMACS_CHEZ_EXECUTABLE)
      add_custom_target(check-emacs-package
        COMMAND "${CHEZ_BUNDLE_PYTHON}" "${PROJECT_SOURCE_DIR}/test/core/chez-package.py"
          "${CMAKE_COMMAND}" "${EMACS_CHEZ_EXECUTABLE}" --embedded "${EMACS_CHEZ_NOTICES}"
        USES_TERMINAL VERBATIM)
    endif()
    set(document_assets catalog.py types.txt render.swift Seti.ttf Seti-LICENSE.txt)
    list(TRANSFORM document_assets PREPEND "${PROJECT_SOURCE_DIR}/nextstep/Cocoa/documents/")
    set(bundle_inputs ${chez_resources} ${libraries} COPYING Chez-LICENSE Chez-NOTICE petite.boot chez.boot)
    list(TRANSFORM bundle_inputs PREPEND "${chez_share}/")
    if(TARGET chez-libraries)
      list(APPEND bundle_inputs ${chez_cache})
    endif()
    # Ninja creates the containing directory of every output. Leave the
    # app itself to bundle.py so it can reject unknown existing bundles.
    set(bundle_app "${CMAKE_CURRENT_BINARY_DIR}/Rev Emacs.app")
    set(bundle_outputs "${bundle_app}" "${CMAKE_CURRENT_BINARY_DIR}/RevEmacs.zip")
    add_custom_command(OUTPUT ${bundle_outputs}
      COMMAND "${CHEZ_BUNDLE_PYTHON}" "${PROJECT_SOURCE_DIR}/scheme/bundle.py"
        "$<TARGET_FILE:emacs>" "${chez_share}" "${bundle_icon}"
      DEPENDS emacs emacsclient scheme/bundle.py "${bundle_icon}" ${document_assets} ${bundle_inputs} VERBATIM)
    add_custom_target(package-emacs DEPENDS ${bundle_outputs})
    # The Ninja clean tool alone cannot remove a non-empty directory.
    set_property(TARGET package-emacs PROPERTY ADDITIONAL_CLEAN_FILES "${bundle_app}")
    # Split Chez installations can build the CLI without the notices
    # needed for a redistributable application.
    if(chez_has_notices)
      add_dependencies(daily-editor package-emacs)
    endif()
  endif()
endif()
