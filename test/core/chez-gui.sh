#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu
dir=$(mktemp -d)
unset CHEZ_EDITOR_PROFILE
export EMACS_CHEZ="$1"
export SHELL=/bin/sh
unset ENV
export CHEZ_EDITOR_STATE="$dir/state"
trap 'rm -f "$dir"/state/*/*.draft "$dir"/state/*/point "$dir"/state/recent/paths; rmdir "$dir"/state/* "$dir/state"; rm -f "$dir/one.ss" "$dir/two" "$dir/lib.sls" "$dir/bad.ss" "$dir/two.new.ss" "$dir/.probe.ss" "$dir/two.org"; rmdir "$dir"' EXIT
printf '* TODO 计划🌟 [0/1]\n- [ ] 中文 😀 [X]\n' >"$dir/two.org"
printf '😀中' >"$dir/one.ss"
printf '(define (answer) 42)' >"$dir/lib.sls"
printf '(oops ]' >"$dir/bad.ss"
printf 'other' >"$dir/two"
if test "$4" = "@embedded"; then
    # Exercise the production --gui entry. Load the timer exactly once even
    # when the keyboard test reloads the profile.
    export CF_TEST_PROBE="$3" CF_TEST_FILE="$dir/two"
    cat "$(dirname "$5")/init.ss" >"$dir/.probe.ss"
    cat >>"$dir/.probe.ss" <<'EOF'
(unless (getenv "CF_TEST_INSTALLED")
  (putenv "CF_TEST_INSTALLED" "1")
  (load-shared-object (getenv "CF_TEST_PROBE"))
  ((foreign-procedure "cf_gui_test" (string) void) (getenv "CF_TEST_FILE")))
EOF
    "$1" --gui --scheme-init="$dir/.probe.ss" "$dir/one.ss"
else
    "$1" --script "$2/test/core/chez-gui.ss" "$3" "${5:-$2/tools/chez/gui.ss}" "$4" "$dir/one.ss" "$dir/two"
fi
printf '😀x你中\n😀x你中' | cmp - "$dir/one.ss"
printf 'test\ntest\ntest' | cmp - "$dir/two.new.ss"
printf external | cmp - "$dir/two"
printf '* DONE 计划🌟 [1/1]\n- [X] 中文 😀 [X]\n' | cmp - "$dir/two.org"
for draft in "$dir"/state/*/*.draft; do
    test ! -e "$draft"
done
echo 'Standalone Cocoa workflow passed'
