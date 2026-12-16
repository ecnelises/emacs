;; SPDX-License-Identifier: GPL-3.0-or-later
(import (chezscheme))
(library-directories (cons (path-parent (car (command-line))) (library-directories)))
(import (cf snapshot) (cf whitespace))

(write-edits
 (reverse
  (fold-trailing-whitespace
   (lambda (edits line start end) (cons (vector start end "") edits))
   '())))
