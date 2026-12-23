# Build Emacs from a fresh tarball or version-control checkout.

# Copyright (C) 2011-2026 Free Software Foundation, Inc.
#
# This file is part of GNU Emacs.
#
# GNU Emacs is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# GNU Emacs is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with GNU Emacs.  If not, see <https://www.gnu.org/licenses/>.
#
# written by Paul Eggert


.PHONY: all revemacs check install clean
all: revemacs
revemacs:
	cmake --preset daily
	cmake --build --preset daily --target daily-editor
check: revemacs
	cmake --build --preset daily
	ctest --preset daily
install: revemacs
	cmake --install out/daily $(if $(prefix),--prefix "$(prefix)")
clean:
	@test ! -f out/daily/CMakeCache.txt || cmake --build --preset daily --target clean
