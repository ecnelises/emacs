# SPDX-License-Identifier: GPL-3.0-or-later
string(RANDOM LENGTH 12 ALPHABET 0123456789abcdef run)
set(dir "${CMAKE_CURRENT_BINARY_DIR}/git-worktree-${run}")
set(main "${dir}/main")
set(link "${dir}/linked tree")
set(name "源 目录/child [1].cpp")
file(MAKE_DIRECTORY "${main}/源 目录")
file(WRITE "${dir}/gitconfig" "")
set(ENV{GIT_CONFIG_NOSYSTEM} 1)
set(ENV{GIT_CONFIG_GLOBAL} "${dir}/gitconfig")
set(ENV{GIT_TERMINAL_PROMPT} 0)
set(ENV{HOME} "${dir}")
set(ENV{USERPROFILE} "${dir}")
set(ENV{CHEZ_EDITOR_STATE} "${dir}/state")
foreach(var GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY
            GIT_NAMESPACE GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS GIT_TEMPLATE_DIR)
  unset(ENV{${var}})
endforeach()
function(repo)
  execute_process(
    COMMAND "${GIT}" -C "${main}" -c user.name=Rev -c user.email=rev@example.invalid
      -c core.autocrlf=false ${ARGN}
    COMMAND_ERROR_IS_FATAL ANY)
endfunction()
repo(init -q -b main)
file(WRITE "${main}/${name}" "int main() {}\n")
file(WRITE "${main}/.gitattributes" "*.cpp conflict-marker-size=13\n")
foreach(member a/first a/missing a/nested/b a/nested/c a/z ab/file)
  file(WRITE "${main}/${member}" "tracked\n")
endforeach()
repo(add -- .)
repo(commit -q -m initial)
repo(branch other)
repo(worktree add -q -b linked "${link}")
execute_process(
  COMMAND "${EDITOR}" --script "${CMAKE_CURRENT_LIST_DIR}/git-worktree.scm"
    "${SHARE}" "${main}" "${link}" "${name}"
  COMMAND_ERROR_IS_FATAL ANY)
file(REMOVE_RECURSE "${dir}")
