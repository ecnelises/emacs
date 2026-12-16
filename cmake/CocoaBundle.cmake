# Complete the in-tree development bundle. Keep generated data separate
# from the checkout, especially DOC, which belongs to this executable.
set(contents "${editor}/nextstep/Emacs.app/Contents")
set(resources "${contents}/Resources")
set(macos "${contents}/MacOS")
# Assemble the skeleton without recursively asking Make to link emacs.
# The configured tree supplies Info.plist and localized version strings.
file(COPY "${source_dir}/nextstep/Cocoa/Emacs.base/Contents/"
          "${editor}/nextstep/Cocoa/Emacs.base/Contents/"
     DESTINATION "${contents}")
file(MAKE_DIRECTORY "${macos}")
file(COPY_FILE "${editor}/src/emacs" "${macos}/Emacs" ONLY_IF_DIFFERENT)

function(link_resource source destination)
  if(IS_SYMLINK "${destination}")
    file(READ_SYMLINK "${destination}" existing)
    if(existing STREQUAL source)
      return()
    endif()
  elseif(EXISTS "${destination}")
    message(FATAL_ERROR "Refusing to overwrite bundle resource ${destination}")
  endif()
  file(CREATE_LINK "${source}" "${destination}" SYMBOLIC)
endfunction()

link_resource("${source_dir}/lisp" "${resources}/lisp")
if(IS_DIRECTORY "${editor}/service-lisp")
  link_resource("${editor}/service-lisp" "${resources}/service-lisp")
endif()
link_resource("${source_dir}/info" "${resources}/info")
link_resource("${editor}/lib-src" "${macos}/libexec")
link_resource("${editor}/lib-src" "${macos}/bin")
if(EXISTS "${editor}/src/emacs.pdmp")
  link_resource("${editor}/src/emacs.pdmp" "${macos}/Emacs.pdmp")
endif()

file(MAKE_DIRECTORY "${resources}/etc")
file(GLOB entries RELATIVE "${source_dir}/etc" "${source_dir}/etc/*")
foreach(entry IN LISTS entries)
  if(NOT entry STREQUAL "DOC" AND NOT entry MATCHES "^[.]")
    link_resource("${source_dir}/etc/${entry}" "${resources}/etc/${entry}")
  endif()
endforeach()
link_resource("${editor}/etc/DOC" "${resources}/etc/DOC")
