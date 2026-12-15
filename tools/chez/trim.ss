;; SPDX-License-Identifier: GPL-3.0-or-later
;; Read literal UTF-8 text.  Emit sorted, half-open character ranges.
(import (chezscheme))
(define text
  (let ((bytes (get-bytevector-all (standard-input-port))))
    (if (eof-object? bytes) "" (utf8->string bytes))))
(display "[")
(let loop ((i 0) (start #f) (comma? #f))
  (let ((c (and (< i (string-length text)) (string-ref text i))))
    (cond
      ((or (not c) (char=? c #\newline) (char=? c #\return))
       (when start
         (when comma? (display ","))
         (printf "[~a,~a,\"\"]" start i))
       (when c (loop (+ i 1) #f (or start comma?))))
      ((or (char=? c #\space) (char=? c #\tab))
       (loop (+ i 1) (or start i) comma?))
      (else (loop (+ i 1) #f comma?)))))
(display "]")
(newline)
