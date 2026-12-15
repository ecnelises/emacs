;; SPDX-License-Identifier: GPL-3.0-or-later
;; Read literal UTF-8 text.  Emit sorted, half-open character ranges.
(import (chezscheme))
(define text
  (let ((bytes (get-bytevector-all (standard-input-port))))
    ;; Chez consumes a leading UTF-8 signature.  In an editor snapshot
    ;; that character is literal buffer content and counts toward offsets.
    (cond
      ((eof-object? bytes) "")
      ((and (>= (bytevector-length bytes) 3)
            (= (bytevector-u8-ref bytes 0) #xef)
            (= (bytevector-u8-ref bytes 1) #xbb)
            (= (bytevector-u8-ref bytes 2) #xbf))
       (string-append "\xFEFF;" (utf8->string bytes)))
      (else (utf8->string bytes)))))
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
