;; SPDX-License-Identifier: GPL-3.0-or-later
(library (cf hooks)
  (export file-hook! remember-positions! install-file-hooks! notify-file remember-positions?)
  (import (chezscheme))

  ;; Registrations belong to a single successful standalone profile load.
  ;; The same init.ss may also be loaded by the full Emacs peer.
  (define staged (make-parameter #f))
  (define live (vector '() #f))

  (define (install-file-hooks! load!)
    (let ((next (vector '() #f)))
      (let ((handlers (parameterize ((staged next)) (load!))))
        (set! live next)
        handlers)))

  (define (file-hook! event callback)
    (unless (and (memq event '(visit before-save after-save before-close))
                 (procedure? callback)
                 (bitwise-bit-set? (procedure-arity-mask callback) 2))
      (error 'file-hook! "Expected a file event and a two-argument handler"))
    (when (staged)
      (vector-set! (staged) 0
        (append (vector-ref (staged) 0) (list (cons event callback))))))

  (define (remember-positions! enabled?)
    (unless (boolean? enabled?) (error 'remember-positions! "Expected a boolean"))
    (when (staged) (vector-set! (staged) 1 enabled?)))

  (define (remember-positions?) (vector-ref live 1))

  (define (notify-file event path value)
    ;; Do not expose mutable save buffers or filenames to profile code.
    (let ((arg (delay (if (string? value) (string->immutable-string value) value))))
      (for-each
        (lambda (entry)
          (when (eq? (car entry) event)
            ((cdr entry) (string->immutable-string path) (force arg))))
        (vector-ref live 0)))))
