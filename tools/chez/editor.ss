;; SPDX-License-Identifier: GPL-3.0-or-later
(import (chezscheme))
(library-directories (cons (path-parent (car (command-line))) (library-directories)))
(import (cf peer) (cf lines))

(peer-serve (cons "trim-line" trim-lines)
            (cons "duplicate-line" duplicate-lines))
