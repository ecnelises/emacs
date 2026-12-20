;; SPDX-License-Identifier: GPL-3.0-or-later
;; Drain the complete snapshot even after finding the first failure.
(import (chezscheme))
(library-directories (cons (path-parent (car (command-line))) (library-directories)))
(import (cf whitespace))

(define failure
  (fold-trailing-whitespace (lambda (first line start end) (or first line)) #f))
(if failure
    (begin
      (fprintf (current-error-port) "Line ~a has trailing whitespace.\n" failure)
      (exit 1))
    (display "No trailing whitespace.\n"))
