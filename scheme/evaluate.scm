;; SPDX-License-Identifier: GPL-3.0-or-later
;; Child process only. Never evaluate document code in the editor heap.
(import (chezscheme))
(library-extensions (cons '(".scm" . ".fasl") (library-extensions)))
(define (evaluate form)
  (call-with-values
    (lambda () (eval form (interaction-environment)))
    (lambda values
      (for-each (lambda (value) (unless (eq? value (void)) (write value) (newline))) values))))
(if (member "repl" (cdr (command-line)))
    (let loop ()
      (display "chez> ") (flush-output-port)
      (when (guard (c (else (display-condition c) (newline) #t))
              (let ((form (read)))
                (and (not (eof-object? form)) (begin (evaluate form) #t))))
        (loop)))
    (let loop ()
      (let ((form (read)))
        (unless (eof-object? form) (evaluate form) (loop)))))
