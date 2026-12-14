# make-docfile receives logical .o names, even though CMake names the
# object files differently.  Preserve order, including the platform
# prefix of DOC, for stable documentation offsets and symbol indices.
function(editor_docfile output)
  set(inputs)
  foreach(name IN LISTS ARGN)
    if(name STREQUAL "-g")
      continue()
    endif()
    string(REGEX REPLACE "[.]o$" ".c" source "${name}")
    if(NOT EXISTS "${PROJECT_SOURCE_DIR}/src/${source}")
      string(REGEX REPLACE "[.]o$" ".m" source "${name}")
    endif()
    list(APPEND inputs "${PROJECT_SOURCE_DIR}/src/${source}")
  endforeach()
  list(REMOVE_DUPLICATES inputs)
  add_custom_command(OUTPUT "${output}"
    COMMAND make-docfile -o "${output}.tmp" -d "${PROJECT_SOURCE_DIR}/src" ${ARGN}
    COMMAND "${CMAKE_COMMAND}" -E copy_if_different "${output}.tmp" "${output}"
    DEPENDS make-docfile ${inputs}
    BYPRODUCTS "${output}.tmp" VERBATIM)
endfunction()

foreach(key DOC_OBJECTS MACHINE_OBJECTS BUILD_OBJECTS)
  separate_arguments(${key} UNIX_COMMAND "${${key}}")
endforeach()
file(MAKE_DIRECTORY "${editor_dir}/etc")
editor_docfile("${editor_dir}/src/globals.h" -g ${DOC_OBJECTS})
editor_docfile("${editor_dir}/etc/DOC" ${MACHINE_OBJECTS} ${DOC_OBJECTS})
add_custom_target(editor_doc DEPENDS "${editor_dir}/etc/DOC")

set(build_objects "")
foreach(object IN LISTS BUILD_OBJECTS)
  get_filename_component(name "${object}" NAME)
  string(REGEX REPLACE "[.]obj$" ".o" name "${name}")
  string(APPEND build_objects "\"${name}\",\n")
endforeach()
file(CONFIGURE OUTPUT "${editor_dir}/buildobj.in" CONTENT "@build_objects@" @ONLY)
add_custom_command(OUTPUT "${editor_dir}/src/buildobj.h"
  COMMAND "${CMAKE_COMMAND}" -E copy_if_different
    "${editor_dir}/buildobj.in" "${editor_dir}/src/buildobj.h"
  DEPENDS "${editor_dir}/buildobj.in" VERBATIM)

set(editor_headers "${editor_dir}/src/globals.h" "${editor_dir}/src/buildobj.h")
if(HOST_CHECK_STRUCTS STREQUAL "true")
  # dmpstruct.awk runs ../lib-src/make-fingerprint in the build tree.
  separate_arguments(headers UNIX_COMMAND "${STRUCT_HEADERS}")
  add_custom_command(OUTPUT "${editor_dir}/src/dmpstruct.h"
    COMMAND "${CMAKE_COMMAND}" "-Dawk=${HOST_AWK}" "-Dheaders=${headers}"
      "-Dscript=${PROJECT_SOURCE_DIR}/src/dmpstruct.awk"
      -P "${CMAKE_CURRENT_LIST_DIR}/DumpStruct.cmake"
    WORKING_DIRECTORY "${editor_dir}/src"
    DEPENDS make-fingerprint ${headers} "${PROJECT_SOURCE_DIR}/src/dmpstruct.awk"
            "${CMAKE_CURRENT_LIST_DIR}/DumpStruct.cmake"
    BYPRODUCTS "${editor_dir}/src/dmpstruct.tmp" VERBATIM)
  list(APPEND editor_headers "${editor_dir}/src/dmpstruct.h")
endif()
add_custom_target(editor_headers DEPENDS ${editor_headers})

if(BUILD_TESTING AND HOST_PDUMPER STREQUAL "yes")
  add_test(NAME editor.data COMMAND "${editor_dir}/src/emacs" -Q --batch
    -l "${PROJECT_SOURCE_DIR}/test/core/editor-data.el" -f ert-run-tests-batch-and-exit)
endif()
