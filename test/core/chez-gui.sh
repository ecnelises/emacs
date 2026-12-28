#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu
dir=$(mktemp -d)
unset CHEZ_EDITOR_PROFILE
export CHEZ_EDITOR_TEST_BACKGROUND=1
export EMACS_CHEZ="$1"
export SHELL=/bin/sh
unset ENV
export CHEZ_EDITOR_STATE="$dir/state"
touch "$dir/.chez-project"
trap 'rm -f "$dir"/state/*/*.draft "$dir"/state/*/point "$dir"/state/recent/paths "$dir"/state/theme.local; rmdir "$dir"/state/* "$dir/state"; rm -f "$dir/.chez-project" "$dir/one.scm" "$dir/two" "$dir/lib.scm" "$dir/bad.scm" "$dir/two.new.scm" "$dir/.probe.scm" "$dir/two.org" "$dir/two.quit"; rmdir "$dir"' EXIT
printf '* TODO 计划🌟 [0/1]\n- [ ] 中文 😀 [X]\n' >"$dir/two.org"
printf '😀中' >"$dir/one.scm"
printf '(define (answer) 42)' >"$dir/lib.scm"
printf '(oops ]' >"$dir/bad.scm"
printf 'other' >"$dir/two"
if test "$4" = "@embedded"; then
    # Exercise the default GUI entry. Load the timer exactly once even
    # when the keyboard test reloads the profile.
    export CF_TEST_PROBE="$3" CF_TEST_FILE="$dir/two"
    cat "$(dirname "$5")/init.scm" >"$dir/.probe.scm"
    cat >>"$dir/.probe.scm" <<'EOF'
(unless (getenv "CF_TEST_INSTALLED")
  (putenv "CF_TEST_INSTALLED" "1")
  (load-shared-object (getenv "CF_TEST_PROBE"))
  ((foreign-procedure "cf_gui_test" (string) void) (getenv "CF_TEST_FILE")))
EOF
    "$1" --scheme-init="$dir/.probe.scm" "$dir/one.scm"
    test -f "$dir/two.quit"
else
    "$1" --script "$2/test/core/chez-gui.scm" "$3" "${5:-$2/scheme/gui.scm}" "$4" "$dir/one.scm" "$dir/two"
fi
printf '😀x你中\n😀x你中' | cmp - "$dir/one.scm"
printf 'test\ntest\ntest' | cmp - "$dir/two.new.scm"
printf external | cmp - "$dir/two"
printf '* DONE 计划🌟 [1/1]\n- [X] 中文 😀 [X]\n* TODO 输入示例\n' | cmp - "$dir/two.org"
for draft in "$dir"/state/*/*.draft; do
    test ! -e "$draft"
done
echo 'Standalone Cocoa workflow passed'
