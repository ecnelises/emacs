;; SPDX-License-Identifier: GPL-3.0-or-later
(library (cf snapshot)
  (export read-snapshot fold-snapshot-chunks fold-snapshot-lines
          call-with-edit-writer write-edits write-json-string)
  (import (chezscheme))

  ;; Prime the transcoder with a single ASCII byte so even the first
  ;; U+FEFF in the real input is text.  Never translate line endings.
  (define (snapshot-port)
    (let* ((input (standard-input-port))
           (first? #t)
           (raw (make-custom-binary-input-port
                 "snapshot"
                 (lambda (bytes start count)
                   (cond
                     ((zero? count) 0)
                     (first?
                      (set! first? #f)
                      (bytevector-u8-set! bytes start 32)
                      1)
                     (else
                      (let ((n (get-bytevector-n! input bytes start count)))
                        (if (eof-object? n) 0 n)))))
                 #f #f #f))
           (port (transcoded-port raw (make-transcoder (utf-8-codec) 'none 'raise))))
      (get-char port)
      port))

  (define (read-snapshot)
    (let ((text (get-string-all (snapshot-port))))
      (if (eof-object? text) "" text)))

  ;; Each call receives a fresh string and its zero-based scalar offset.
  (define (fold-snapshot-chunks step seed)
    (let ((port (snapshot-port)))
      (let loop ((offset 0) (state seed))
        (let ((chunk (get-string-n port 16384)))
          (if (eof-object? chunk)
              state
              (loop (+ offset (string-length chunk)) (step state offset chunk)))))))

  ;; Match the editor's logical lines, including LF and the empty line
  ;; after a final LF.  Accumulate long lines without repeated prefix copies.
  (define (fold-snapshot-lines step seed)
    (let ((line 0) (start 0) (parts '()))
      (define (emit state suffix)
        (let ((text (if (null? parts) suffix
                        (apply string-append (reverse (cons suffix parts))))))
          (set! parts '())
          (let ((next (step state line start text)))
            (set! line (+ line 1))
            (set! start (+ start (string-length text)))
            next)))
      (define (scan state offset chunk)
        (let ((size (string-length chunk)))
          (let loop ((i 0) (from 0) (state state))
            (cond
              ((= i size)
               (when (< from size)
                 (set! parts (cons (if (zero? from) chunk (substring chunk from size))
                                   parts)))
               state)
              ((char=? (string-ref chunk i) #\newline)
               (loop (+ i 1) (+ i 1) (emit state (substring chunk from (+ i 1)))))
              (else (loop (+ i 1) from state))))))
      (emit (fold-snapshot-chunks scan seed) "")))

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

  ;; Only a normal return completes the array.  The host waits for
  ;; successful exit and validates all offsets against the same snapshot.
  (define (call-with-edit-writer produce)
    (let ((out (transcoded-port (standard-output-port)
                                (make-transcoder (utf-8-codec) 'none 'raise)))
          (first? #t) (last 0))
      (define (emit start end text)
        (unless (and (fixnum? start) (fixnum? end)
                     (<= last start end) (string? text))
          (error 'write-edits "invalid or unordered edit" start end text))
        (unless first? (write-char #\, out))
        (write-char #\[ out)
        (display start out)
        (write-char #\, out)
        (display end out)
        (write-char #\, out)
        (write-json-string text out)
        (write-char #\] out)
        (set! last end)
        (set! first? #f))
      (write-char #\[ out)
      (produce emit)
      (write-char #\] out)
      (newline out)
      (flush-output-port out)))

  (define (write-edits edits)
    (call-with-edit-writer
     (lambda (emit)
       (for-each
        (lambda (edit)
          (unless (and (vector? edit) (= (vector-length edit) 3))
            (error 'write-edits "invalid edit" edit))
          (emit (vector-ref edit 0) (vector-ref edit 1) (vector-ref edit 2)))
        edits)))))
