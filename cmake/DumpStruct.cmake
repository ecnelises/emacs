set(ENV{POSIXLY_CORRECT} 1)
separate_arguments(awk UNIX_COMMAND "${awk}")
execute_process(COMMAND ${awk} -f "${script}" ${headers}
  OUTPUT_FILE dmpstruct.h.tmp COMMAND_ERROR_IS_FATAL ANY)
file(RENAME dmpstruct.h.tmp dmpstruct.h)
