;; SPDX-License-Identifier: GPL-3.0-or-later
;; Child process only. Never evaluate document code in the editor heap.
(import (chezscheme))
(library-extensions (cons '(".scm" . ".fasl") (library-extensions)))
(define (evaluate form)
  (call-with-values
    (lambda () (eval form (interaction-environment)))
    (lambda values
      (for-each (lambda (value) (unless (eq? value (void)) (write value) (newline))) values))))
;; The editor constructs this request from plain data. The body is read
;; and evaluated only in this child after the user's confirmation.
(define (babel request)
  (let ((mode (car request)) (vars (cadr request)) (code (open-string-input-port (caddr request))))
    (for-each (lambda (item) (set-top-level-value! (string->symbol (car item)) (cdr item))) vars)
    (parameterize ((current-input-port (open-string-input-port "")))
      (let loop ((last (void)))
        (let ((form (read code)))
          (cond ((eof-object? form)
                 (when (and (eq? mode 'value) (not (eq? last (void)))) (write last) (newline)))
                ((memq mode '(both interactive)) (evaluate form) (loop (void)))
                (else
                 (call-with-values
                   (lambda () (eval form (interaction-environment)))
                   (lambda results (loop (if (null? results) (void) (car results))))))))))))
(cond
  ((member "babel" (cdr (command-line)))
   (let loop ()
     (let ((request (read)))
       (unless (eof-object? request)
         (if (eq? (car request) 'interactive)
             (guard (e (else (display-condition e) (newline))) (babel request))
             (babel request))
         (when (member "session" (cdr (command-line)))
           (write-char #\nul) (flush-output-port) (loop))))))
  ((member "repl" (cdr (command-line)))
    (let loop ()
      (display "chez> ") (flush-output-port)
      (when (guard (c (else (display-condition c) (newline) #t))
              (let ((form (read)))
                (and (not (eof-object? form)) (begin (evaluate form) #t))))
        (loop))))
  (else
    (let loop ()
      (let ((form (read)))
        (unless (eof-object? form) (evaluate form) (loop)))))
)
