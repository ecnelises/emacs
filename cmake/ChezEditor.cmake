# SPDX-License-Identifier: GPL-3.0-or-later
# A matching kernel, header and boot files are required. The installed
# interpreter is a build input only, never a subprocess of the editor.
if(EMACS_CHEZ_EXECUTABLE)
  file(REAL_PATH "${EMACS_CHEZ_EXECUTABLE}" chez_binary)
  get_filename_component(chez_machine "${chez_binary}" DIRECTORY)
elseif(NOT EMACS_CHEZ_MACHINE)
  message(FATAL_ERROR "Provide EMACS_CHEZ_EXECUTABLE or EMACS_CHEZ_MACHINE with a matching Chez kernel and boot images.")
endif()
set(EMACS_CHEZ_MACHINE "${chez_machine}" CACHE PATH "Chez directory with scheme.h and libkernel.a")
set(machine "${EMACS_CHEZ_MACHINE}")
foreach(input scheme.h libkernel.a libz.a liblz4.a petite.boot chez.boot)
  if(NOT EXISTS "${machine}/${input}")
    message(FATAL_ERROR "Missing ${machine}/${input}. Set EMACS_CHEZ_MACHINE to the matching Chez machine directory.")
  endif()
endforeach()

add_executable(emacsclient lib-src/rev-emacsclient.cpp)
target_link_libraries(emacsclient PRIVATE emacs_core)
add_executable(emacs src/core/chez-main.cpp ${chez_native_sources})
add_dependencies(emacs emacsclient)
chez_syntax(emacs)
target_include_directories(emacs PRIVATE "${machine}")
set_target_properties(emacs PROPERTIES ENABLE_EXPORTS ON CXX_EXTENSIONS OFF)
target_link_libraries(emacs PRIVATE "${machine}/libkernel.a"
  "${machine}/liblz4.a" "${machine}/libz.a" ${CMAKE_DL_LIBS})
if(APPLE)
  option(EMACS_DEFAULT_COCOA "Open a window by default" OFF)
  if(EMACS_DEFAULT_COCOA)
    target_compile_definitions(emacs PRIVATE EMACS_DEFAULT_COCOA)
  endif()
  target_sources(emacs PRIVATE src/core/chez-cocoa.m)
  target_compile_options(emacs PRIVATE "$<$<COMPILE_LANGUAGE:OBJC>:-fobjc-arc>")
  target_link_options(emacs PRIVATE -Wl,-export_dynamic)
  target_link_libraries(emacs PRIVATE chez_metal iconv ncurses)
else()
  find_package(Threads REQUIRED)
  target_link_libraries(emacs PRIVATE emacs_core Threads::Threads ncurses m)
endif()

set(chez_share "${CMAKE_CURRENT_BINARY_DIR}/share/chez-emacs")
foreach(boot petite.boot chez.boot)
  configure_file("${machine}/${boot}" "${chez_share}/${boot}" COPYONLY)
endforeach()
file(GLOB libraries CONFIGURE_DEPENDS RELATIVE "${PROJECT_SOURCE_DIR}/scheme"
  "${PROJECT_SOURCE_DIR}/scheme/cf/*.scm")
set(chez_resources org-tex.py ssh-file.py babel-python.py babel-ruby.rb evaluate.scm native.scm tty.scm gui.scm init.scm DAILY.md WORKBENCH.md KEYS.md EXTENSIONS.md review.scm EDITING-NOTES.md METAL.md REMOTE.md REMOTE-BENCH.md ORG.md)
foreach(source IN LISTS chez_resources libraries)
  configure_file("scheme/${source}" "${chez_share}/${source}" COPYONLY)
endforeach()
# Build one relocatable library with the compiler that matches the
# embedded kernel. Profiles and front ends stay source-loaded for reload.
option(EMACS_CHEZ_PRECOMPILE "Precompile embedded Scheme libraries" ON)
set(chez_cache "${chez_share}/editor.fasl")
if(EMACS_CHEZ_PRECOMPILE AND EMACS_CHEZ_EXECUTABLE AND NOT CMAKE_CROSSCOMPILING
    AND "${chez_machine}" STREQUAL "${machine}")
  set(chez_stage "${CMAKE_CURRENT_BINARY_DIR}/chez-libraries")
  configure_file(scheme/compile.scm "${chez_stage}/compile.scm" COPYONLY)
  set(staged_libraries)
  foreach(source IN LISTS libraries)
    configure_file("scheme/${source}" "${chez_stage}/${source}" COPYONLY)
    list(APPEND staged_libraries "${chez_stage}/${source}")
  endforeach()
  add_custom_command(OUTPUT "${chez_cache}"
    COMMAND "${chez_binary}" --script compile.scm ${libraries}
    COMMAND "${CMAKE_COMMAND}" -E copy editor.fasl "${chez_cache}"
    WORKING_DIRECTORY "${chez_stage}"
    DEPENDS "${chez_binary}" "${machine}/chez.boot" "${chez_stage}/compile.scm" ${staged_libraries}
    VERBATIM)
  add_custom_target(chez-libraries DEPENDS "${chez_cache}")
  add_dependencies(emacs chez-libraries)
else()
  file(REMOVE "${chez_cache}")
endif()
configure_file(COPYING "${chez_share}/COPYING" COPYONLY)
if(chez_has_pcre)
  configure_file(scheme/PCRE2-LICENCE.md "${chez_share}/PCRE2-LICENCE.md" COPYONLY)
  list(APPEND chez_resources PCRE2-LICENCE.md)
else()
  file(REMOVE "${chez_share}/PCRE2-LICENCE.md")
endif()
foreach(notice LICENSE NOTICE)
  if(EXISTS "${machine}/../../../${notice}")
    configure_file("${machine}/../../../${notice}" "${chez_share}/Chez-${notice}" COPYONLY)
  endif()
endforeach()
install(TARGETS emacs emacsclient RUNTIME DESTINATION bin)
# Install the current manifest only. A reused build tree can contain
# libraries from a previous checkout or an older optional profile.
foreach(source IN LISTS chez_resources ITEMS COPYING petite.boot chez.boot)
  install(FILES "${chez_share}/${source}" DESTINATION share/chez-emacs)
endforeach()
foreach(source IN LISTS libraries)
  install(FILES "${chez_share}/${source}" DESTINATION share/chez-emacs/cf)
endforeach()
install(FILES "${chez_share}/Chez-LICENSE" "${chez_share}/Chez-NOTICE" "${chez_cache}"
        DESTINATION share/chez-emacs OPTIONAL)
add_custom_target(daily-editor ALL DEPENDS emacs)

if(BUILD_TESTING)
  find_program(CHEZ_TEST_PYTHON python3)
  if(CHEZ_TEST_PYTHON)
    add_test(NAME core.changes COMMAND "${CHEZ_TEST_PYTHON}"
      "${PROJECT_SOURCE_DIR}/test/core/changes.py" "$<TARGET_FILE:chez_text>")
    add_test(NAME core.emacs COMMAND "${CHEZ_TEST_PYTHON}"
      "${PROJECT_SOURCE_DIR}/test/core/chez-tty.py" --embedded "$<TARGET_FILE:emacs>" "${chez_share}")
    chez_pty_timeout(core.emacs 90)
    function(chez_workflow name script)
      add_test(NAME core.${name} COMMAND "${CHEZ_TEST_PYTHON}"
        "${PROJECT_SOURCE_DIR}/test/core/${script}-workflow.py" ${ARGN} "$<TARGET_FILE:emacs>" "${chez_share}")
      chez_pty_timeout(core.${name} 60)
    endfunction()
    chez_workflow(services service)
    chez_workflow(palette palette)
    chez_workflow(profile profile)
    chez_workflow(actions action --embedded)
    chez_workflow(git git --embedded)
    chez_workflow(language language --embedded)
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
    chez_workflow(org-list org-list --embedded)
    chez_workflow(org-clock org-clock --embedded)
    chez_workflow(org-attach org-attach --embedded)
    chez_workflow(org-options org-options --embedded)
    chez_workflow(org-table org-table --embedded)
    chez_workflow(org-babel org-babel --embedded)
    chez_workflow(org-export org-export --embedded)
    chez_workflow(org-parity org-parity --embedded)
    chez_workflow(org-time org-time --embedded)
    chez_workflow(org-links org-links --embedded)
    chez_workflow(org-sort org-sort --embedded)
    chez_workflow(org-capture org-capture --embedded)
    chez_workflow(org-agenda org-agenda --embedded)
    chez_workflow(semantic semantic --embedded)
    chez_workflow(evaluate evaluate --embedded)
    chez_workflow(ssh ssh --embedded)
    chez_workflow(navigation navigation --embedded)
    chez_workflow(special special --embedded)
    chez_workflow(extensions extensions --embedded)
    chez_workflow(display display --embedded)
    chez_workflow(buffers buffers --embedded)
    chez_workflow(new-buffer new-buffer --embedded)
    chez_workflow(project project --embedded)
    chez_workflow(scripts scripts --embedded)
    chez_workflow(commands commands --embedded)
    chez_workflow(mouse mouse --embedded)
    chez_workflow(editing editing --embedded)
    chez_workflow(registers registers --embedded)
    chez_workflow(kmacro kmacro --embedded)
    chez_workflow(regexp regexp --embedded)
    chez_workflow(structure structure --embedded)
    chez_workflow(files files --embedded)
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
      if(APPLE)
        # Explicit opt-in. This starts a single local OpenSSH session.
        add_custom_target(check-emacs-openssh
          COMMAND "${CHEZ_TEST_PYTHON}" "${PROJECT_SOURCE_DIR}/test/core/openssh-workflow.py"
            --embedded "$<TARGET_FILE:emacs>" "${chez_share}" "$<TARGET_FILE:emacs-remote>"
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
          "${CMAKE_COMMAND}" "${EMACS_CHEZ_EXECUTABLE}" --embedded
        USES_TERMINAL VERBATIM)
    endif()
    set(bundle_inputs ${chez_resources} ${libraries} COPYING Chez-LICENSE Chez-NOTICE petite.boot chez.boot)
    list(TRANSFORM bundle_inputs PREPEND "${chez_share}/")
    if(TARGET chez-libraries)
      list(APPEND bundle_inputs "${chez_cache}")
    endif()
    # Ninja creates the containing directory of every output. Leave the
    # app itself to bundle.py so it can reject unknown existing bundles.
    set(bundle_app "${CMAKE_CURRENT_BINARY_DIR}/Rev Emacs.app")
    set(bundle_outputs "${bundle_app}" "${CMAKE_CURRENT_BINARY_DIR}/RevEmacs.zip")
    add_custom_command(OUTPUT ${bundle_outputs}
      COMMAND "${CHEZ_BUNDLE_PYTHON}" "${PROJECT_SOURCE_DIR}/scheme/bundle.py"
        "$<TARGET_FILE:emacs>" "${chez_share}" "${bundle_icon}"
      DEPENDS emacs emacsclient scheme/bundle.py "${bundle_icon}" ${bundle_inputs} VERBATIM)
    add_custom_target(package-emacs DEPENDS ${bundle_outputs})
    # The Ninja clean tool alone cannot remove a non-empty directory.
    set_property(TARGET package-emacs PROPERTY ADDITIONAL_CLEAN_FILES "${bundle_app}")
    # Split Chez installations can build the CLI without the notices
    # needed for a redistributable application.
    if(EXISTS "${chez_share}/Chez-LICENSE" AND EXISTS "${chez_share}/Chez-NOTICE")
      add_dependencies(daily-editor package-emacs)
    endif()
  endif()
endif()
