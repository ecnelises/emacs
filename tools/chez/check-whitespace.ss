;; SPDX-License-Identifier: GPL-3.0-or-later
;; A stdin checker for cf-emacs-review-check.  Report the first failure.
(import (chezscheme))
(library-directories (cons (path-parent (car (command-line))) (library-directories)))
(import (cf snapshot))

(define text (read-snapshot))
(let loop ((i 0) (line 1) (space? #f))
  (let ((c (and (< i (string-length text)) (string-ref text i))))
    (cond
      ((and space? (or (not c) (char=? c #\return) (char=? c #\newline)))
       (fprintf (current-error-port) "Line ~a has trailing whitespace.\n" line)
       (exit 1))
      ((not c) (display "No trailing whitespace.\n"))
      ((char=? c #\return)
       (loop (if (and (< (+ i 1) (string-length text))
                      (char=? (string-ref text (+ i 1)) #\newline))
                 (+ i 2) (+ i 1))
             (+ line 1) #f))
      ((char=? c #\newline) (loop (+ i 1) (+ line 1) #f))
      (else (loop (+ i 1) line (or (char=? c #\space) (char=? c #\tab)))))))
