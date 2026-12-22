;; SPDX-License-Identifier: GPL-3.0-or-later
;; Host-neutral projection of source-relative spans. A hint occupies
;; zero characters. Org substitutions replace a nonempty source range.
(library (cf inline)
  (export inline-line inline-visible inline-project)
  (import (chezscheme))
  (define (inline-line index start)
    (and index (hashtable-ref index start #f)))
  (define (inline-visible index active)
    (let ((out '()) (bytes 0) (images 0))
      (when index
        (vector-for-each
          (lambda (start)
            (unless (eqv? start active)
              (for-each (lambda (s)
                          (let* ((label (vector-ref s 2)) (png? (bytevector? label)))
                            (when png?
                              (set! images (+ 1 images))
                              (set! bytes (+ bytes (bytevector-length label))))
                            (when (or (not png?) (and (<= images 64) (<= bytes 16777216)))
                              (set! out
                                (cons (vector (+ start (vector-ref s 0)) (+ start (vector-ref s 1))
                                              (if png? label (string->utf8 label))
                                              (cond (png? 2) ((and (> (vector-length s) 3) (eq? (vector-ref s 3) 'hint)) 3)
                                                    ((and (> (vector-length s) 3) (vector-ref s 3)) 1)
                                                    (else 0))) out)))))
                        (inline-line index start))))
          (hashtable-keys index)))
      out))
  ;; Map projected terminal characters back to scalar offsets for
  ;; highlighting, mouse hit testing and selection.
  (define (inline-project s items)
    (define out (open-output-string))
    (define offsets '())
    (define (copy a b)
      (do ((i a (+ i 1))) ((= i b))
        (write-char (string-ref s i) out) (set! offsets (cons i offsets))))
    (let loop ((a 0) (rest items))
      (if (null? rest)
          (begin (copy a (string-length s))
                 (values (get-output-string out) (list->vector (reverse (cons (string-length s) offsets)))))
          (let ((item (car rest)))
            (copy a (vector-ref item 0))
            (string-for-each (lambda (c) (write-char c out) (set! offsets (cons (vector-ref item 0) offsets)))
                             (vector-ref item 2))
            (loop (vector-ref item 1) (cdr rest))))))
)
