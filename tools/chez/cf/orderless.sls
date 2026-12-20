;; SPDX-License-Identifier: GPL-3.0-or-later
;; Keep matching and candidate identity identical in both interactive hosts.
(library (cf orderless)
  (export orderless-filter orderless-matcher)
  (import (chezscheme) (cf daily))

  (define (components s)
    (let loop ((i 0) (start #f) (out '()))
      (let ((end (= i (string-length s))))
        (if (or end (char-whitespace? (string-ref s i)))
            (let ((next (if start (cons (substring s start i) out) out)))
              (if end (reverse next) (loop (+ i 1) #f next)))
            (loop (+ i 1) (or start i) out)))))

  (define (compile-word w)
    (let* ((n (string-length w)) (exclude? (and (> n 1) (char=? (string-ref w 0) #\!)))
           (scan (literal-scanner (if exclude? (substring w 1 n) w))))
      (lambda (s)
        (call/cc
          (lambda (return)
            (scan s 0 (string-length s) (lambda (a b) (return (not exclude?))))
            exclude?)))))

  ;; Input candidates are folded once per picker, outside the keystroke loop.
  (define (orderless-matcher query)
    (let ((tests (map compile-word (components (string-foldcase query)))))
      (lambda (s) (for-all (lambda (test) (test s)) tests))))

  (define (display-label s)
    (let ((label (if (> (string-length s) 260) (string-append (substring s 0 259) "…")
                     (string-copy s))))
      (do ((i 0 (+ i 1))) ((= i (string-length label)) label)
        (when (char<? (string-ref label i) #\space) (string-set! label i #\space)))))

  ;; Each row pairs a label with an opaque value. Two identical labels
  ;; can refer to different lines or buffers. Return a bounded display
  ;; window while matching against all rows and the full, unclipped text.
  (define (orderless-filter rows)
    (define entries
      (list->vector (map (lambda (r) (cons (string-foldcase (car r)) r)) rows)))
    (lambda (query)
      (define match? (orderless-matcher query))
      (define hits 0)
      (define labels '()) (define targets '())
      (vector-for-each
        (lambda (e)
          (when (match? (car e))
            (when (< hits 200)
              (set! labels (cons (display-label (cadr e)) labels))
              (set! targets (cons (cddr e) targets)))
            (set! hits (+ hits 1))))
        entries)
      (values (list->vector (reverse labels)) (list->vector (reverse targets)) hits))))
