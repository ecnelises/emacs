set(gl_dir "${editor_dir}/lib")
set(gl_rules "${CMAKE_CURRENT_LIST_DIR}/Gnulib.mk")
read_host_settings("${gl_dir}" "${gl_rules}" cmake-gnulib GL_SOURCES GL_FLAGS GL_HEADERS)
separate_arguments(gl_sources UNIX_COMMAND "${GL_SOURCES}")
separate_arguments(gl_headers UNIX_COMMAND "${GL_HEADERS}")
list(TRANSFORM gl_sources PREPEND "lib/")
list(TRANSFORM gl_headers PREPEND "${gl_dir}/")
host_include_paths(gl_options "${gl_dir}" "${GL_FLAGS}")

# The configured gnulib rules still expand the replacement system headers.
# Publish their paths to Ninja so it waits for them even on a clean build.
add_custom_target(gnulib_headers
  COMMAND "${GNU_MAKE}" "-j${EMACS_MAKE_JOBS}" -C "${gl_dir}"
    -f Makefile -f "${gl_rules}" cmake-gnulib-headers
  BYPRODUCTS ${gl_headers} VERBATIM)

add_library(editor_gnulib STATIC ${gl_sources})
add_dependencies(editor_gnulib gnulib_headers)
target_compile_options(editor_gnulib PRIVATE "SHELL:${gl_options}")
set_target_properties(editor_gnulib PROPERTIES
  OUTPUT_NAME gnu ARCHIVE_OUTPUT_DIRECTORY "${gl_dir}")
