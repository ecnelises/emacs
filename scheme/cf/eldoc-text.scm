;; SPDX-License-Identifier: GPL-3.0-or-later
(library (cf eldoc-text)
  (export eldoc-floor eldoc-compact eldoc-detail eldoc-entry)
  (import (chezscheme))

  ;; Find the last item starting at or before point.
  (define (eldoc-floor items start point)
    (let loop ((a 0) (b (vector-length items)))
      (if (= a b) (- a 1)
          (let ((m (quotient (+ a b) 2)))
            (if (<= (start (vector-ref items m)) point)
                (loop (+ m 1) b) (loop a m))))))

  (define (eldoc-compact s a b . ignored)
    (let* ((out (open-output-string))
           (holes (if (pair? ignored) (car ignored) '#()))
           (k (max 0 (eldoc-floor holes car a))))
      (let loop ((i a) (space? #f))
        (cond ((>= i b) (get-output-string out))
              ((>= (- i a) 1024) (display "…" out) (get-output-string out))
              ((and (< k (vector-length holes)) (<= (car (vector-ref holes k)) i))
               (let ((end (cdr (vector-ref holes k))))
                 (set! k (+ k 1))
                 (if (<= end i) (loop i space?) (loop end (positive? (port-position out))))))
              ((char-whitespace? (string-ref s i))
               (loop (+ i 1) (positive? (port-position out))))
              (else
               (when space? (write-char #\space out))
               (write-char (string-ref s i) out)
               (loop (+ i 1) #f))))))

  (define (eldoc-detail s a b)
    (let loop ((i a) (j b))
      (cond ((>= i j) #f)
            ((char-whitespace? (string-ref s i)) (loop (+ i 1) j))
            ((char-whitespace? (string-ref s (- j 1))) (loop i (- j 1)))
            (else (substring s i (min j (+ i 16384)))))))

  (define (eldoc-entry signature argument detail)
    (and signature
         (string-append signature
           (if (and argument (positive? argument)) (format "    [argument ~a]" argument) "")
           (if detail (string-append "\n\n" detail) "")))))
