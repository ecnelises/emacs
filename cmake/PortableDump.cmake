# Resolve the destinations passed to loadup.el, even in a build without
# native compilation.  A self-contained Cocoa build has its own layout.
set(destinations "${CMAKE_CURRENT_LIST_DIR}/DumpPaths.mk")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
  "${destinations}" "${PROJECT_SOURCE_DIR}/Makefile.in")
execute_process(COMMAND "${GNU_MAKE}" -s -C "${editor_dir}" -f Makefile
  -f "${destinations}" cmake-destinations
  OUTPUT_VARIABLE layout COMMAND_ERROR_IS_FATAL ANY)
foreach(key BIN_DESTDIR ELN_DESTDIR)
  if(NOT layout MATCHES "(^|\n)${key}=([^\n]+)")
    message(FATAL_ERROR "Missing ${key} in dump configuration")
  endif()
  set(${key} "${CMAKE_MATCH_2}")
endforeach()

set(run_clean "${CMAKE_COMMAND}" -E env --unset=EMACSDATA --unset=EMACSDOC
  --unset=EMACSLOADPATH --unset=EMACSPATH)
set(dump_dir "${editor_dir}/src")
set(dump_args --bin-dest "${BIN_DESTDIR}" --eln-dest "${ELN_DESTDIR}")
set(loadup "$<TARGET_FILE:temacs>" --batch ${HOST_BUILD_DETAILS} -l loadup)
set(bootstrap "${dump_dir}/bootstrap-emacs")
set(lisp_stamp "${dump_dir}/cmake-lisp.stamp")

# Charset generation can update files in the checkout. Finish it before
# running either loadup or byte compilation, even on incremental builds.
add_custom_target(editor_charsets
  COMMAND ${run_clean} ${host_make} "-j${EMACS_MAKE_JOBS}" cmake-charsets
  COMMAND ${run_clean} "${GNU_MAKE}" -C "${editor_dir}/lib-src" all
  DEPENDS editor_tools USES_TERMINAL VERBATIM)

set(sign_bootstrap)
if(HOST_CODESIGN STREQUAL "yes")
  set(sign_bootstrap COMMAND codesign -s - -f "${bootstrap}")
endif()
add_custom_command(OUTPUT "${bootstrap}" "${bootstrap}.pdmp"
  COMMAND ${run_clean} "${GNU_MAKE}" -C "${editor_dir}/lisp" update-subdirs
  COMMAND "${CMAKE_COMMAND}" -E copy "$<TARGET_FILE:temacs>" "${bootstrap}"
  ${sign_bootstrap}
  COMMAND ${run_clean} ${loadup} --temacs=pbootstrap ${dump_args}
  COMMAND ${run_clean} ${host_make} cmake-compile-first
  WORKING_DIRECTORY "${dump_dir}"
  DEPENDS temacs editor_charsets editor_doc "${PROJECT_SOURCE_DIR}/lisp/loadup.el"
  USES_TERMINAL VERBATIM)
add_custom_target(editor_bootstrap DEPENDS "${bootstrap}" "${bootstrap}.pdmp")

# Make checks its own transitive dependencies every time. Only a changed
# stamp, DOC or executable should force a new portable dump.
add_custom_target(editor_lisp
  COMMAND ${run_clean} ${host_make} "-j${EMACS_MAKE_JOBS}" cmake-lisp.stamp
  DEPENDS editor_bootstrap BYPRODUCTS "${lisp_stamp}" USES_TERMINAL VERBATIM)

# Replace the executable by rename to preserve versioned hard links made
# by loadup.el.  Let loadup publish the versioned executable and dump.
add_custom_command(OUTPUT "${dump_dir}/emacs" "${dump_dir}/emacs.pdmp"
  COMMAND "${CMAKE_COMMAND}" -E copy "$<TARGET_FILE:temacs>" emacs.tmp
  COMMAND "${CMAKE_COMMAND}" -E rename emacs.tmp emacs
  COMMAND ${run_clean} LC_ALL=C ${loadup} --temacs=pdump ${dump_args}
  COMMAND "${CMAKE_COMMAND}" -E copy emacs.pdmp bootstrap-emacs.pdmp
  WORKING_DIRECTORY "${dump_dir}"
  DEPENDS temacs editor_lisp "${lisp_stamp}" "${editor_dir}/etc/DOC"
  USES_TERMINAL VERBATIM)
add_custom_target(emacs ALL DEPENDS "${dump_dir}/emacs" "${dump_dir}/emacs.pdmp")
if(HOST_BUNDLE STREQUAL "ns-app" AND NOT APPLE)
  add_custom_command(TARGET emacs POST_BUILD
    COMMAND ${run_clean} "${GNU_MAKE}" -C "${editor_dir}/nextstep" all VERBATIM)
endif()
