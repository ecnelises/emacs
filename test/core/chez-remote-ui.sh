#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Use the real editor and workspace helper. Only this fixture can resolve ssh.
set -eu
dir=$(mktemp -d)
dir=$(cd "$dir" && pwd -P)
src="$dir/project name/src"
trap 'rm -f "$dir/hold" "$dir/starts" "$dir/ssh" "$dir/.ui.scm" "$dir/local.txt" "$dir/passed" "$src/测试 note.txt"; rmdir "$src" "$dir/project name" "$dir"' EXIT
mkdir -p "$src"
printf 'first 😀\n' >"$src/测试 note.txt"
printf 'local\n' >"$dir/local.txt"
touch "$dir/hold"
cat >"$dir/ssh" <<'SSH'
#!/bin/sh
set -eu
test "$#" = 9
test "$1" = -T
test "$7" = --
test "$8" = dev@fixture
test "$9" = 'emacs-remote --workspace'
echo ssh >>"$CF_FIXTURE/starts"
while test -e "$CF_FIXTURE/hold"; do /bin/sleep 0.03; done
exec "$CF_TEST_HELPER" --workspace
SSH
chmod 700 "$dir/ssh"
export CHEZ_EDITOR_STATE=off CHEZ_EDITOR_TEST_BACKGROUND=1
export CF_FIXTURE="$dir" CF_REMOTE_UI_PROBE="$2" CF_TEST_HELPER="$4"
unset CHEZ_EDITOR_PROFILE EMACS_COCOA_METAL
cat "$3/init.scm" >"$dir/.ui.scm"
cat >>"$dir/.ui.scm" <<'SCM'
(load-shared-object (getenv "CF_REMOTE_UI_PROBE"))
((foreign-procedure "cf_remote_ui_test" (string) void) (getenv "CF_FIXTURE"))
SCM
PATH="$dir" "$1" --gui --scheme-init="$dir/.ui.scm" "$dir/local.txt"
test -f "$dir/passed"
printf 'outside\n' | cmp - "$src/测试 note.txt"
echo "Cocoa async SSH completion, cancellation, navigation, save, conflict, revert and undo/redo passed"
