;; SPDX-License-Identifier: GPL-3.0-or-later
(import (chezscheme))
(library-directories (cons (path-parent (car (command-line))) (library-directories)))
(import (cf peer))

(define (checked view)
  (when (peer-error view)
    (error 'trim-cursor "peer operation failed" (peer-slot view) (peer-error view)))
  view)

;; Scan backwards in bounded reads. A long line need only send its
;; suffix, even if the trailing whitespace itself spans several pages.
(define (proposal view)
  (let* ((bounds (peer-value (checked view)))
         (start (vector-ref bounds 0))
         (end (vector-ref bounds 1)))
    (define (submit a b)
      (if (= a b) (vector view 'submit)
          (vector view 'submit (vector (vector a b "")))))
    (let page ((limit end) (stop end))
      (if (= limit start)
          (submit start stop)
          (let* ((from (max start (- limit 8192)))
                 (answer (peer-round (vector view 'read from limit)))
                 (text (peer-value (checked (vector-ref answer 0)))))
            (let scan ((i (- limit 1)) (stop stop))
              (if (< i from)
                  (page from stop)
                  (let ((c (string-ref text (- i from))))
                    (cond
                      ((and (= i (- end 1)) (char=? c #\newline))
                       (scan (- i 1) i))
                      ((and (= i (- stop 1)) (char=? c #\return))
                       (scan (- i 1) i))
                      ((memv c '(#\space #\tab)) (scan (- i 1) stop))
                      (else (submit (+ i 1) stop)))))))))))

(define views (vector->list (peer-connect)))
(define lines
  (apply peer-round (map (lambda (view) (vector view 'line)) views)))
(vector-for-each checked (apply peer-round (map proposal (vector->list lines))))
