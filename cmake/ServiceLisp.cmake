# These libraries are loaded on demand.  Keep them out of the preload
# stamp so an extension edit never causes a new portable dump.  Both
# terminal load-path and the development app point to the checkout.
add_custom_target(editor_dump DEPENDS "${dump_dir}/emacs" "${dump_dir}/emacs.pdmp")

function(editor_service name)
  set(source "${PROJECT_SOURCE_DIR}/lisp/${name}.el")
  set(inputs "${source}" "${CMAKE_CURRENT_FUNCTION_LIST_FILE}"
      "${PROJECT_SOURCE_DIR}/lisp/emacs-lisp/bytecomp.el"
      "${PROJECT_SOURCE_DIR}/lisp/emacs-lisp/byte-opt.el")
  foreach(dep IN LISTS ARGN)
    list(APPEND inputs "${PROJECT_SOURCE_DIR}/lisp/${dep}.elc")
  endforeach()
  add_custom_command(OUTPUT "${source}c"
    COMMAND ${run_clean} "${dump_dir}/emacs" -Q --batch
      --eval "(setq load-prefer-newer t)" -f batch-byte-compile "${source}"
    DEPENDS editor_dump ${inputs}
    COMMENT "Compiling ${name}.el" VERBATIM)
  set(service_bytecode ${service_bytecode} "${source}c" PARENT_SCOPE)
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
