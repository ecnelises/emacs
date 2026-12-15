;; SPDX-License-Identifier: GPL-3.0-or-later
(library (cf snapshot)
  (export read-snapshot write-edits)
  (import (chezscheme))

  ;; Chez's UTF-8 transcoder consumes an initial signature.  It is an
  ;; ordinary character in editor text, including when repeated.
  (define (read-snapshot)
    (let ((bytes (get-bytevector-all (standard-input-port))))
      (if (eof-object? bytes)
          ""
          (let* ((signature? (and (>= (bytevector-length bytes) 3)
                                 (= (bytevector-u8-ref bytes 0) #xef)
                                 (= (bytevector-u8-ref bytes 1) #xbb)
                                 (= (bytevector-u8-ref bytes 2) #xbf)))
                 (port (open-bytevector-input-port
                        bytes (make-transcoder (utf-8-codec) 'none 'raise)))
                 (text (get-string-all port)))
            (string-append (if signature? "\xFEFF;" "")
                           (if (eof-object? text) "" text))))))

  (define (write-json-string text port)
    (write-char #\" port)
    (string-for-each
     (lambda (c)
       (case c
         ((#\" #\\) (write-char #\\ port) (write-char c port))
         (else
          (if (char<? c #\space)
              (fprintf port "\\u~4,'0x" (char->integer c))
              (write-char c port)))))
     text)
    (write-char #\" port))

  ;; Edits are ordered vectors #(start end replacement).  Let the host
  ;; check the upper bound and version against its original snapshot.
  (define (write-edits edits)
    (let ((out (transcoded-port (standard-output-port)
                                (make-transcoder (utf-8-codec) 'none 'raise))))
      (display "[" out)
      (let loop ((rest edits) (last 0))
        (unless (null? rest)
          (let ((edit (car rest)))
            (unless (and (vector? edit) (= (vector-length edit) 3)
                         (fixnum? (vector-ref edit 0)) (fixnum? (vector-ref edit 1))
                         (<= last (vector-ref edit 0) (vector-ref edit 1))
                         (string? (vector-ref edit 2)))
              (error 'write-edits "invalid or unordered edit" edit))
            (unless (eq? rest edits) (display "," out))
            (fprintf out "[~a,~a," (vector-ref edit 0) (vector-ref edit 1))
            (write-json-string (vector-ref edit 2) out)
            (display "]" out)
            (loop (cdr rest) (vector-ref edit 1)))))
      (display "]" out)
      (newline out)
      (flush-output-port out))))
