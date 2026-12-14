find_package(Clang CONFIG REQUIRED)
find_program(AUDIT_CLANG clang HINTS "${LLVM_TOOLS_BINARY_DIR}" NO_DEFAULT_PATH REQUIRED)
add_library(gc_audit MODULE audit.cpp)
target_compile_features(gc_audit PRIVATE cxx_std_23)
target_include_directories(gc_audit SYSTEM PRIVATE ${CLANG_INCLUDE_DIRS} ${LLVM_INCLUDE_DIRS})
target_link_libraries(gc_audit PRIVATE clang-cpp LLVM)

if(BUILD_TESTING)
  add_test(NAME gc.audit-objc COMMAND "${AUDIT_CLANG}" -fsyntax-only
    -fplugin=$<TARGET_FILE:gc_audit> -Xclang -verify
    "${CMAKE_CURRENT_SOURCE_DIR}/cases.m")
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
  set(EMACS_AUDIT_FILES "" CACHE STRING
    "C and Objective-C sources under src to audit (empty means all configured sources)")
  if(NOT EMACS_AUDIT_FILES)
    set(EMACS_AUDIT_FILES ${editor_C_sources} ${editor_OBJC_sources})
  endif()
  foreach(source IN LISTS EMACS_AUDIT_FILES)
    if(source IN_LIST editor_C_sources)
      list(APPEND audit_C "${PROJECT_SOURCE_DIR}/src/${source}")
    elseif(source IN_LIST editor_OBJC_sources)
      list(APPEND audit_OBJC "${PROJECT_SOURCE_DIR}/src/${source}")
    else()
      message(STATUS "Skipping unconfigured audit source ${source}")
    endif()
  endforeach()
  if(NOT audit_C AND NOT audit_OBJC)
    message(FATAL_ERROR "No configured sources selected for audit")
  endif()
  add_custom_target(audit-editor)
  foreach(lang C OBJC)
    if(audit_${lang})
      separate_arguments(audit_flags UNIX_COMMAND "${editor_${lang}_flags}")
      if(EMACS_AUDIT_STRICT)
        list(APPEND audit_flags -Xclang -plugin-arg-emacs-gc -Xclang strict)
      endif()
      add_custom_target(audit-editor-${lang}
        COMMAND "${AUDIT_CLANG}" -fsyntax-only -fplugin=$<TARGET_FILE:gc_audit>
          -DEMACS_CORE ${audit_flags} ${audit_${lang}}
        DEPENDS gc_audit editor_headers USES_TERMINAL VERBATIM)
      add_dependencies(audit-editor audit-editor-${lang})
    endif()
  endforeach()
endif()
