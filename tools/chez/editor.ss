;; SPDX-License-Identifier: GPL-3.0-or-later
(import (chezscheme))
(library-directories (cons (path-parent (car (command-line))) (library-directories)))
(import (cf peer) (cf lines) (cf editor))

(define (insert-from source)
  (lambda (views)
    (vector-for-each
     (lambda (view) (editor-request (insert-resource! view source) 'submit))
     views)))

(peer-serve (cons "trim-line" trim-lines)
            (cons "duplicate-line" duplicate-lines)
            (cons "page-forward" page-forward)
            (cons "page-backward" page-backward)
            (cons "insert-file" (insert-from 'file))
            (cons "insert-output" (insert-from 'process)))
