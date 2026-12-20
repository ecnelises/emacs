;; SPDX-License-Identifier: GPL-3.0-or-later
(library (cf whitespace)
  (export fold-trailing-whitespace fold-trailing-ranges)
  (import (chezscheme) (cf snapshot))

  ;; Report half-open ranges.  Unlike snapshot line numbers, the checker's
  ;; diagnostics count CR, LF and CRLF as single breaks and start at one.
  (define (fold-trailing-whitespace step seed)
    (fold-trailing-ranges fold-snapshot-chunks step seed))

  (define (fold-trailing-ranges chunks step seed)
    (let ((line 1) (start #f) (cr? #f) (end 0))
      (define (finish state pos)
        (if start
            (let ((next (step state line start pos)))
              (set! start #f)
              next)
            state))
      (define (scan state offset chunk)
        (let ((size (string-length chunk)))
          (set! end (+ offset size))
          (let loop ((i 0) (state state))
            (if (= i size)
                state
                (let ((c (string-ref chunk i)))
                  (cond
                    ((or (char=? c #\return) (char=? c #\newline))
                     (let ((next (finish state (+ offset i))))
                       (unless (and cr? (char=? c #\newline))
                         (set! line (+ line 1)))
                       (set! cr? (char=? c #\return))
                       (loop (+ i 1) next)))
                    (else
                     (set! cr? #f)
                     (set! start (and (or (char=? c #\space) (char=? c #\tab))
                                      (or start (+ offset i))))
                     (loop (+ i 1) state))))))))
      (let ((state (chunks scan seed)))
        (finish state end)))))
