;; SPDX-License-Identifier: GPL-3.0-or-later
;; Linear literal search over Unicode scalar positions. A match may span
;; several pages. Search and replace consume non-overlapping matches.
(library (cf literal)
  (export literal-scanner literal-matcher literal-finder)
  (import (chezscheme) (only (cf editor) editor-query))

  (define (compile-pattern pattern fold?)
    (define n (string-length pattern))
    (define needle (if fold? (string-copy pattern) (string->immutable-string pattern)))
    (define table (make-vector n 0))
    (define (advance k ch)
      (cond ((char=? ch (string-ref needle k)) (+ k 1))
            ((zero? k) 0)
            (else (advance (vector-ref table (- k 1)) ch))))
    (when (zero? n) (error 'search "empty search"))
    (when fold?
      (do ((i 0 (+ i 1))) ((= i n))
        (string-set! needle i (char-foldcase (string-ref needle i)))))
    (do ((i 1 (+ i 1))) ((= i n))
      (vector-set! table i (advance (vector-ref table (- i 1)) (string-ref needle i))))
    (lambda (s start stop offset carry visit)
      ;; A scanner carries a partial match across pages. Without a
      ;; visitor return the start of the first hit, or #f on exhaustion.
      (let loop ((i start) (k carry))
        (if (>= i stop) (and visit k)
            (let* ((ch (string-ref s i))
                   (next (advance k (if fold? (char-foldcase ch) ch))))
              (cond ((< next n) (loop (+ i 1) next))
                    ((not visit) (- (+ i 1) n))
                    (else
                     (let ((end (+ offset i 1))) (visit (- end n) end))
                     (loop (+ i 1) 0))))))))

  (define (literal-finder pattern)
    (let ((scan (compile-pattern pattern #f)) (n (string-length pattern)))
      (lambda (s start)
        (and (>= (- (string-length s) start) n) (scan s start (string-length s) 0 0 #f)))))

  (define (literal-matcher pattern)
    (let ((find (literal-finder pattern)))
      (case-lambda
        ((s) (and (find s 0) #t))
        ((s start) (and (find s start) #t)))))

  (define (literal-scanner pattern . options)
    (let ((scan (compile-pattern pattern (and (pair? options) (car options)))))
      (lambda (source start stop visit)
        (if (string? source)
            (scan source start stop 0 0 visit)
            (let page ((offset start) (k 0))
              (when (< offset stop)
                (let* ((limit (min stop (+ offset 8192)))
                       (s (if (procedure? source) (source offset limit)
                              (editor-query source 'read offset limit))))
                  (page limit (scan s 0 (string-length s) offset k visit))))))
        (void)))))
