# These libraries are loaded on demand.  Keep them out of the preload
# stamp so an extension edit never causes a new portable dump.  Keep
# source links beside the bytecode for find-function and load-prefer-newer.
set(service_dir "${editor_dir}/service-lisp")
file(MAKE_DIRECTORY "${service_dir}")
add_custom_target(editor_dump DEPENDS "${dump_dir}/emacs" "${dump_dir}/emacs.pdmp")

function(editor_service name)
  cmake_parse_arguments(lib "" "SOURCE" "INPUTS" ${ARGN})
  if(NOT lib_SOURCE)
    set(lib_SOURCE "${name}")
  endif()
  set(source "${PROJECT_SOURCE_DIR}/lisp/${lib_SOURCE}.el")
  set(link "${service_dir}/${name}.el")
  get_filename_component(directory "${link}" DIRECTORY)
  file(MAKE_DIRECTORY "${directory}")
  set(inputs "${source}" ${lib_INPUTS} "${CMAKE_CURRENT_FUNCTION_LIST_FILE}"
      "${PROJECT_SOURCE_DIR}/lisp/emacs-lisp/bytecomp.el"
      "${PROJECT_SOURCE_DIR}/lisp/emacs-lisp/byte-opt.el")
  foreach(dep IN LISTS lib_UNPARSED_ARGUMENTS)
    list(APPEND inputs "${service_dir}/${dep}.elc")
  endforeach()
  add_custom_command(OUTPUT "${link}c" BYPRODUCTS "${link}"
    COMMAND "${CMAKE_COMMAND}" -E create_symlink "${source}" "${link}"
    COMMAND ${run_shared} "${dump_dir}/emacs" -Q --batch
      --eval "(setq load-prefer-newer t)" -f batch-byte-compile "${link}"
    DEPENDS editor_dump ${inputs}
    COMMENT "Compiling ${name}.el" VERBATIM)
  set(service_bytecode ${service_bytecode} "${link}c" PARENT_SCOPE)
endfunction()

# Compile providers first.  Macro and cl-defstruct consumers must be
# rebuilt when their providers change, even if the consumer did not.
set(service_bytecode)
editor_service(cf-emacs-snapshot)
editor_service(cf-emacs-file cf-emacs-snapshot)
editor_service(cf-emacs-save cf-emacs-file)
editor_service(cf-emacs-refactoring cf-emacs-snapshot cf-emacs-file cf-emacs-save)
editor_service(cf-emacs-check cf-emacs-snapshot)
editor_service(cf-emacs-review cf-emacs-check cf-emacs-snapshot)
editor_service(cf-emacs-remote cf-emacs-refactoring)
editor_service(cf-emacs-recover cf-emacs-remote cf-emacs-review)
editor_service(cf-emacs-peer cf-emacs-refactoring cf-emacs-review)
editor_service(cf-emacs-peer-rpc cf-emacs-peer)
editor_service(cf-emacs-workspace cf-emacs-review)
editor_service(cf-emacs-chez cf-emacs-peer-rpc cf-emacs-workspace)
editor_service(cf-emacs-chez-edit cf-emacs-chez)
editor_service(cf-emacs-page-peer cf-emacs-recover cf-emacs-peer-rpc)
editor_service(memory-report SOURCE emacs-lisp/memory-report)
editor_service(pixel-scroll INPUTS "${PROJECT_SOURCE_DIR}/lisp/mwheel.el")
editor_service(jsonrpc)
editor_service(eglot jsonrpc SOURCE progmodes/eglot)
editor_service(cf-emacs-eglot eglot cf-emacs-review)
editor_service(cf-emacs-rename cf-emacs-eglot cf-emacs-workspace)
# Terminal startup looks up term/NAME relative to load-path.
editor_service(term/xterm INPUTS "${PROJECT_SOURCE_DIR}/lisp/term/tty-colors.el")
foreach(driver IN ITEMS fbterm konsole rxvt screen st tmux)
  editor_service(term/${driver} term/xterm)
endforeach()
add_custom_target(editor_services DEPENDS ${service_bytecode})

if(BUILD_TESTING)
  add_test(NAME editor.bytecode COMMAND ${run_clean} "${dump_dir}/emacs" -Q --batch
    -l "${PROJECT_SOURCE_DIR}/test/core/service-bytecode.el"
    -f core-check-service-bytecode ${service_bytecode})
endif()
