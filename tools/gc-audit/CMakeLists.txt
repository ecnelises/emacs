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
  list(JOIN EMACS_AUDIT_FILES " " audit_files)
  add_custom_target(audit-editor
    COMMAND "${GNU_MAKE}" -C "${editor_dir}/src" -f Makefile
      -f "${CMAKE_CURRENT_SOURCE_DIR}/audit.mk" gc-audit
      "AUDIT_CLANG=${AUDIT_CLANG}" "AUDIT_PLUGIN=$<TARGET_FILE:gc_audit>"
      "AUDIT_FILES=${audit_files}" "AUDIT_STRICT=$<IF:$<BOOL:${EMACS_AUDIT_STRICT}>,ON,OFF>"
    DEPENDS gc_audit emacs USES_TERMINAL VERBATIM)
endif()
