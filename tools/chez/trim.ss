;; SPDX-License-Identifier: GPL-3.0-or-later
(import (chezscheme))
(library-directories (cons (path-parent (car (command-line))) (library-directories)))
(import (cf snapshot))

(define text (read-snapshot))
(let loop ((i 0) (start #f) (edits '()))
  (let ((c (and (< i (string-length text)) (string-ref text i))))
    (cond
      ((or (not c) (char=? c #\newline) (char=? c #\return))
       (let ((edits (if start (cons (vector start i "") edits) edits)))
         (if c
             (loop (+ i 1) #f edits)
             (write-edits (reverse edits)))))
      ((or (char=? c #\space) (char=? c #\tab))
       (loop (+ i 1) (or start i) edits))
      (else (loop (+ i 1) #f edits)))))
