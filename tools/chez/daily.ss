;; SPDX-License-Identifier: GPL-3.0-or-later
(import (chezscheme))
(library-directories (cons (path-parent (car (command-line))) (library-directories)))
(import (cf peer) (cf daily))

(profile-serve '#() (daily-bindings "C-c e") (daily-commands "C-c e"))
