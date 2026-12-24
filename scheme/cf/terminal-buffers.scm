;; SPDX-License-Identifier: GPL-3.0-or-later
;; PTYs are selectable buffers, but never documents for save or recovery.
(library (cf terminal-buffers)
  (export register-terminal! terminal-buffers terminal-buffer? terminal-buffer-id
          terminal-buffer-directory terminal-buffer-name terminal-buffer-label choose-live-buffer)
  (import (chezscheme))

  (define-record-type terminal-buffer (fields id directory name))
  (define sessions '())
  (define (terminal-buffers)
    ;; The native pump also reaps hidden sessions. Keep the same record
    ;; identity for still-live rows when refreshing Ibuffer.
    (unless (null? sessions)
      (let ((live (foreign-procedure "cf_term_exists" (unsigned) int)))
        (set! sessions (filter (lambda (s) (positive? (live (terminal-buffer-id s)))) sessions))))
    sessions)
  (define (register-terminal! id dir kind)
    (define old (find (lambda (s) (= id (terminal-buffer-id s))) (terminal-buffers)))
    (define name (format "*~a: ~a*" (cond ((string? kind) "debugger") (kind "REPL") (else "terminal"))
                         (if (string? kind) (path-last kind) (path-last dir))))
    (set! sessions
      (cons (or old (make-terminal-buffer id (string->immutable-string dir) (string->immutable-string name)))
            (remq old sessions))))
  (define (terminal-buffer-label s)
    (string-append (terminal-buffer-name s) "  " (terminal-buffer-directory s)))

  (define (choose-live-buffer choose title documents initial)
    (let* ((count (length documents)) (live (terminal-buffers))
           (labels (append documents (map terminal-buffer-label live)))
           (i (choose title (list->vector labels) initial)))
      (if (< i count) i (list-ref live (- i count))))))
