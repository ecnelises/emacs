find_package(Clang CONFIG REQUIRED)
find_program(AUDIT_CLANG clang HINTS "${LLVM_TOOLS_BINARY_DIR}" NO_DEFAULT_PATH REQUIRED)
add_library(gc_audit MODULE audit.cpp)
target_compile_features(gc_audit PRIVATE cxx_std_23)
target_include_directories(gc_audit SYSTEM PRIVATE ${CLANG_INCLUDE_DIRS} ${LLVM_INCLUDE_DIRS})
target_link_libraries(gc_audit PRIVATE clang-cpp LLVM)

if(BUILD_TESTING)
  add_test(NAME gc.audit COMMAND "${AUDIT_CLANG}" -fsyntax-only
    -fplugin=$<TARGET_FILE:gc_audit> -Xclang -verify
    "${CMAKE_CURRENT_SOURCE_DIR}/cases.c")
  add_test(NAME gc.audit-strict COMMAND "${AUDIT_CLANG}" -fsyntax-only
    -Xclang -plugin-arg-emacs-gc -Xclang strict
    -fplugin=$<TARGET_FILE:gc_audit> -Xclang -verify=strict
    "${CMAKE_CURRENT_SOURCE_DIR}/cases.c")
endif()

if(EMACS_BUILD_EDITOR)
  option(EMACS_AUDIT_STRICT "Treat audit diagnostics as errors" OFF)
  set(default_files
    buffer.c search.c eval.c alloc.c thread.c emacs-module.c sort.c bytecode.c
    data.c fns.c window.c frame.c editfns.c insdel.c fileio.c process.c keyboard.c
    xdisp.c textprop.c marker.c minibuf.c font.c xfaces.c)
  set(EMACS_AUDIT_FILES "${default_files}" CACHE STRING
    "Semicolon-separated source names under src to audit")
  set(audit_sources)
  foreach(source IN LISTS EMACS_AUDIT_FILES)
    if(source IN_LIST editor_C_sources)
      list(APPEND audit_sources "${PROJECT_SOURCE_DIR}/src/${source}")
    else()
      message(STATUS "Skipping unconfigured audit source ${source}")
    endif()
  endforeach()
  if(NOT audit_sources)
    message(FATAL_ERROR "No configured C sources selected for audit")
  endif()
  separate_arguments(audit_flags UNIX_COMMAND "${editor_C_flags}")
  if(EMACS_AUDIT_STRICT)
    list(APPEND audit_flags -Xclang -plugin-arg-emacs-gc -Xclang strict)
  endif()
  add_custom_target(audit-editor
    COMMAND "${AUDIT_CLANG}" -fsyntax-only -fplugin=$<TARGET_FILE:gc_audit>
      -DEMACS_CORE ${audit_flags} ${audit_sources}
    DEPENDS gc_audit editor_headers USES_TERMINAL VERBATIM)
endif()
