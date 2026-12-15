# SPDX-License-Identifier: GPL-3.0-or-later
set(dir "${CMAKE_CURRENT_BINARY_DIR}/remote-test")
file(MAKE_DIRECTORY "${dir}")
set(path "${dir}/sample 中.txt")
string(LENGTH "${path}" length)
string(REPEAT "x" 32767 prefix)
file(WRITE "${path}" "${prefix}😀tail")
set(open "ER1 ${length}\n${path}")
file(WRITE "${dir}/input" "${open}P 1\nP 0\n")
execute_process(COMMAND "${READER}" --stdio INPUT_FILE "${dir}/input"
  OUTPUT_VARIABLE result COMMAND_ERROR_IS_FATAL ANY TIMEOUT 4)
if(NOT result STREQUAL "ER1 1 32775 32767 8\n😀tailER1 0 32775 0 32767\n${prefix}")
  message(FATAL_ERROR "Unexpected UTF-8 page framing")
endif()

# Cross the input buffer boundary repeatedly, including inside a command.
string(REPEAT "P 1\n" 800 requests)
string(REPEAT "ER1 1 32775 32767 8\n😀tail" 800 replies)
file(WRITE "${dir}/input" "${open}${requests}")
execute_process(COMMAND "${READER}" --stdio INPUT_FILE "${dir}/input"
  OUTPUT_VARIABLE result COMMAND_ERROR_IS_FATAL ANY TIMEOUT 4)
if(NOT result STREQUAL replies)
  message(FATAL_ERROR "Lost or duplicated requests during read-ahead")
endif()

function(reject input expected)
  file(WRITE "${dir}/bad" "${input}")
  execute_process(COMMAND "${READER}" --stdio INPUT_FILE "${dir}/bad"
    OUTPUT_VARIABLE output RESULT_VARIABLE status TIMEOUT 4)
  if(NOT status STREQUAL expected OR NOT output STREQUAL "")
    message(FATAL_ERROR "Expected reader exit ${expected}, got ${status}")
  endif()
endfunction()
reject("ER1 3\nabcP 0\n" 1)
reject("ER1 100000\n" 1)
reject("${open}P -1\n" 1)
reject("${open}P 0" 1)
string(REPEAT "0" 120 oversized)
reject("${open}P ${oversized}\n" 1)
reject("${open}P 2\n" 7)
reject("${open}P 9223372036854775807\n" 7)
string(LENGTH "${dir}" dir_length)
reject("ER1 ${dir_length}\n${dir}P 0\n" 3)

# Conditional requests must still check the range.  Only a matching
# BLAKE3 digest can omit the payload, with no separator before the next frame.
file(WRITE "${path}" "abc")
set(digest "6437b3ac38465133ffb63b75273a8db548c558465d79db03fd359c6cd5bd9d85")
string(REPEAT "0" 64 miss)
file(WRITE "${dir}/input" "${open}C ${digest} 0\nC ${miss} 0\n")
execute_process(COMMAND "${READER}" --stdio INPUT_FILE "${dir}/input"
  OUTPUT_VARIABLE result COMMAND_ERROR_IS_FATAL ANY TIMEOUT 4)
if(NOT result STREQUAL "SAME 0 3 0 3\nER1 0 3 0 3\nabc")
  message(FATAL_ERROR "Unexpected conditional reply: ${result}")
endif()
reject("${open}C ${digest} 1\n" 7)
reject("${open}C abc 0\n" 1)
string(REPEAT "z" 64 bad)
reject("${open}C ${bad} 0\n" 1)

# The draft starts at page revision 1.  Delete all three characters,
# then insert them again.  Replaying revision 1 must fail even though
# the content digest matches again.
set(empty "af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262")
set(deletion "E ${digest} 1 0 3 0\n")
set(insert "E ${empty} 2 0 0 3\nabc")
set(page "ER1 0 3 0 3\nabc")
function(check_edit frames expected status)
  file(WRITE "${dir}/input" "${open}P 0\n${frames}")
  execute_process(COMMAND "${READER}" --stdio INPUT_FILE "${dir}/input"
    OUTPUT_VARIABLE result RESULT_VARIABLE code TIMEOUT 4)
  file(READ "${path}" disk)
  if(NOT code STREQUAL status OR NOT result STREQUAL "${page}${expected}"
     OR NOT disk STREQUAL "abc")
    message(FATAL_ERROR "Unexpected draft response or disk write, status ${code}")
  endif()
endfunction()
check_edit("${deletion}${insert}${deletion}" "EDIT 2 ${empty}\nEDIT 3 ${digest}\n" 8)
check_edit("${deletion}P 0\n${insert}" "EDIT 2 ${empty}\n${page}" 8)
check_edit("E ${miss} 1 0 3 0\n" "" 8)
check_edit("E ${digest} 1 0 4 0\n" "" 9)
check_edit("E ${digest} 1 0 1 65409\n" "" 1)
check_edit("E ${digest} 1 0 1 4\nabc" "" 1)
string(REPEAT "x" 65406 too_long)
check_edit("E ${digest} 1 0 0 65406\n${too_long}" "" 9)
