;; SPDX-License-Identifier: GPL-3.0-or-later
(library (cf anzu)
  (export make-anzu-search)
  (import (chezscheme) (cf hooks) (cf daily))

  ;; Only one query is retained per session. Bound work independently of the
  ;; number of hits. Search itself always works beyond these display limits.
  (define (make-anzu-search run workspace view selection focused)
    (define key #f) (define positions #f) (define limited? #f)
    (define (refresh! query size revision)
      (let ((next (make-eqv-hashtable)))
        (set! limited?
          (call/cc
            (lambda (stop)
              ((literal-scanner query) (lambda (a b) (view 'read a b)) 0 size
                (lambda (a b)
                  (let ((n (hashtable-size next)))
                    (when (= n 10000) (stop #t))
                    (hashtable-set! next a (+ n 1)))))
              #f)))
        (set! positions next)
        (set! key revision)))
    (lambda (query)
      (run "find-next" query)
      (let ((size (view 'size)) (i (focused)))
        (if (or (not (anzu-mode?)) (> size 4194304) (string=? query ""))
            "find-next"
            (let ((revision (list (workspace 'id i) (view 'stamp i) (view 'scope) query)))
              (unless (equal? revision key) (refresh! query size revision))
              (let*-values (((p m) (selection))
                            ((k) (hashtable-ref positions (min p (or m p)) #f)))
                (format "Match ~a/~a~a" (or k "–") (hashtable-size positions) (if limited? "+" ""))))))))
)
