# Host tools use gnulib's generated headers, but never globals.h.  In
# particular make-docfile must run before any editor object can compile.
set(gnulib "${editor_dir}/lib/libgnu.a")
add_custom_target(editor_gnulib
  COMMAND "${GNU_MAKE}" "-j${EMACS_MAKE_JOBS}" lib
  WORKING_DIRECTORY "${editor_dir}" BYPRODUCTS "${gnulib}"
  USES_TERMINAL VERBATIM)

set(tool_dir "${editor_dir}/lib-src")
set(tool_rules "${CMAKE_CURRENT_LIST_DIR}/HostTools.mk")
set(tool_template "${PROJECT_SOURCE_DIR}/lib-src/Makefile.in")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
  "${tool_rules}" "${tool_template}")
if("${tool_template}" IS_NEWER_THAN "${tool_dir}/Makefile")
  execute_process(COMMAND ./config.status lib-src/Makefile
    WORKING_DIRECTORY "${editor_dir}" COMMAND_ERROR_IS_FATAL ANY)
endif()
execute_process(COMMAND "${GNU_MAKE}" -s -C "${tool_dir}" -f Makefile -f "${tool_rules}" cmake-tools
  OUTPUT_VARIABLE tool_settings COMMAND_ERROR_IS_FATAL ANY)
foreach(key TOOLS TOOL_FLAGS TOOL_LDFLAGS TOOL_LIBS ETAGS_LIBS CLIENT_LIBS
            MAIL_FLAGS MAIL_LIBS GAME_DIR)
  if(NOT tool_settings MATCHES "(^|\n)${key}=([^\n]*)")
    message(FATAL_ERROR "Missing ${key} in host tool configuration")
  endif()
  set(${key} "${CMAKE_MATCH_2}")
endforeach()
separate_arguments(configured_tools UNIX_COMMAND "${TOOLS}")
string(REPLACE "-I. " "-I${tool_dir} " TOOL_FLAGS "${TOOL_FLAGS}")
foreach(dir src lib)
  string(REPLACE "-I../${dir} " "-I${editor_dir}/${dir} " TOOL_FLAGS "${TOOL_FLAGS}")
endforeach()
foreach(key TOOL_LIBS ETAGS_LIBS CLIENT_LIBS MAIL_LIBS)
  separate_arguments(${key} UNIX_COMMAND "${${key}}")
endforeach()

set(native_tools hexl)
set_target_properties(hexl PROPERTIES RUNTIME_OUTPUT_DIRECTORY "${tool_dir}")
foreach(tool IN ITEMS make-fingerprint make-docfile etags ebrowse emacsclient movemail update-game-score)
  if(NOT tool IN_LIST configured_tools)
    continue()
  endif()
  list(APPEND native_tools "${tool}")
  add_executable(${tool} "lib-src/${tool}.c")
  set_target_properties(${tool} PROPERTIES RUNTIME_OUTPUT_DIRECTORY "${tool_dir}")
  add_dependencies(${tool} editor_gnulib)
  target_compile_options(${tool} PRIVATE "SHELL:${TOOL_FLAGS}")
  target_link_options(${tool} PRIVATE "SHELL:${TOOL_LDFLAGS}")
  target_link_libraries(${tool} PRIVATE "${gnulib}" ${TOOL_LIBS})
  if(tool STREQUAL "etags")
    target_link_libraries(etags PRIVATE ${ETAGS_LIBS})
  elseif(tool STREQUAL "emacsclient")
    target_link_libraries(emacsclient PRIVATE ${CLIENT_LIBS})
  elseif(tool STREQUAL "movemail")
    target_sources(movemail PRIVATE lib-src/pop.c)
    target_compile_options(movemail PRIVATE "SHELL:${MAIL_FLAGS}")
    target_link_libraries(movemail PRIVATE ${MAIL_LIBS})
  elseif(tool STREQUAL "update-game-score")
    target_compile_definitions(update-game-score PRIVATE HAVE_SHARED_GAME_DIR="${GAME_DIR}")
  endif()
endforeach()
list(JOIN native_tools " " native_tool_names)
add_custom_target(editor_tools DEPENDS ${native_tools})

if(BUILD_TESTING)
  add_test(NAME tools.fingerprint COMMAND "${CMAKE_COMMAND}"
    "-DTOOL=$<TARGET_FILE:make-fingerprint>"
    "-DPLACEHOLDER=${PROJECT_SOURCE_DIR}/lib/fingerprint.c"
    -P "${PROJECT_SOURCE_DIR}/test/core/fingerprint.cmake")
  foreach(tool IN ITEMS etags ebrowse emacsclient)
    add_test(NAME tools.${tool} COMMAND ${tool} --version)
    set_tests_properties(tools.${tool} PROPERTIES PASS_REGULAR_EXPRESSION "${tool} .*([0-9]+)[.]([0-9]+)")
  endforeach()
endif()
