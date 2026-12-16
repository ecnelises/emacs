;; SPDX-License-Identifier: GPL-3.0-or-later
(import (chezscheme))
(library-directories (cons (path-parent (car (command-line))) (library-directories)))
(import (cf snapshot) (cf whitespace))

(call-with-edit-writer
 (lambda (emit)
   (fold-trailing-whitespace
    (lambda (state line start end) (emit start end ""))
    #f)))
