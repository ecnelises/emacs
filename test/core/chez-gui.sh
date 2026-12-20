#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu
dir=$(mktemp -d)
unset CHEZ_EDITOR_PROFILE
export EMACS_CHEZ="$1"
export SHELL=/bin/sh
unset ENV
export CHEZ_EDITOR_STATE="$dir/state"
trap 'rm -f "$dir"/state/*/*.draft "$dir"/state/*/point; rmdir "$dir"/state/* "$dir/state"; rm -f "$dir/one.ss" "$dir/two" "$dir/lib.sls" "$dir/bad.ss" "$dir/two.new.ss"; rmdir "$dir"' EXIT
printf '😀中' >"$dir/one.ss"
printf '(define (answer) 42)' >"$dir/lib.sls"
printf '(oops ]' >"$dir/bad.ss"
printf 'other' >"$dir/two"
"$1" --script "$2/test/core/chez-gui.ss" "$3" "${5:-$2/tools/chez/gui.ss}" "$4" "$dir/one.ss" "$dir/two"
printf '😀x你中\n😀x你中' | cmp - "$dir/one.ss"
printf 'test\ntest\ntest' | cmp - "$dir/two.new.ss"
printf external | cmp - "$dir/two"
for draft in "$dir"/state/*/*.draft; do
    test ! -e "$draft"
done
echo 'Standalone Cocoa workflow passed'
