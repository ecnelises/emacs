# These libraries are loaded on demand.  Keep them out of the preload
# stamp so an extension edit never causes a new portable dump.  Keep
# source links beside the bytecode for find-function and load-prefer-newer.
set(service_dir "${editor_dir}/service-lisp")
file(MAKE_DIRECTORY "${service_dir}")
add_custom_target(editor_dump DEPENDS "${dump_dir}/emacs" "${dump_dir}/emacs.pdmp")

function(editor_service name)
  set(source "${PROJECT_SOURCE_DIR}/lisp/${name}.el")
  get_filename_component(base "${name}" NAME)
  set(link "${service_dir}/${base}.el")
  set(inputs "${source}" "${CMAKE_CURRENT_FUNCTION_LIST_FILE}"
      "${PROJECT_SOURCE_DIR}/lisp/emacs-lisp/bytecomp.el"
      "${PROJECT_SOURCE_DIR}/lisp/emacs-lisp/byte-opt.el")
  foreach(dep IN LISTS ARGN)
    get_filename_component(provider "${dep}" NAME)
    list(APPEND inputs "${service_dir}/${provider}.elc")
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
editor_service(cf-emacs-page-peer cf-emacs-recover cf-emacs-peer-rpc)
editor_service(progmodes/eglot)
editor_service(cf-emacs-eglot progmodes/eglot cf-emacs-review)
editor_service(cf-emacs-rename cf-emacs-eglot)
add_custom_target(editor_services DEPENDS ${service_bytecode})

if(BUILD_TESTING)
  add_test(NAME editor.bytecode COMMAND ${run_clean} "${dump_dir}/emacs" -Q --batch
    -l "${PROJECT_SOURCE_DIR}/test/core/service-bytecode.el"
    -f core-check-service-bytecode ${service_bytecode})
endif()
