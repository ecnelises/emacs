#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu
dir=$(mktemp -d)
export CHEZ_EDITOR_STATE="$dir/state"
trap 'rmdir "$dir"/state/* "$dir/state"; rm -f "$dir/one" "$dir/two"; rmdir "$dir"' EXIT
printf '😀中' >"$dir/one"
printf 'other' >"$dir/two"
"$1" --script "$2/test/core/chez-gui.ss" "$3" "$2/tools/chez/gui.ss" "$4" "$dir/one" "$dir/two"
printf '😀x你中\n😀x你中' | cmp - "$dir/one"
printf external | cmp - "$dir/two"
echo 'Standalone Cocoa workflow passed'
