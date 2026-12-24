;; SPDX-License-Identifier: GPL-3.0-or-later
;; Time-slice untrusted or runaway Scheme commands with Chez engines.
;; Nested calls reuse the enclosing engine's budget.
(library (cf budget)
  (export run-with-budget eval-budget eval-budget!)
  (import (chezscheme))

  (define fuel-limit 5000000)
  (define active-engine? (make-parameter #f))

  (define (eval-budget) fuel-limit)
  (define (eval-budget! ticks)
    (unless (and (fixnum? ticks) (<= 10000 ticks 1000000000))
      (error 'eval-budget! "Expected a fixnum between 10000 and 1000000000"))
    (set! fuel-limit ticks)
    ticks)

  (define run-with-budget
    (case-lambda
      ((thunk) (run-with-budget thunk fuel-limit))
      ((thunk fuel)
       (if (active-engine?)
           (thunk)
           (let ((eng (make-engine
                        (lambda ()
                          (parameterize ((active-engine? #t))
                            (guard (c (else (cons 'error c)))
                              (call-with-values thunk (lambda vals (cons 'ok vals)))))))))
             (eng fuel
               (lambda (ticks res)
                 (if (and (pair? res) (eq? (car res) 'error))
                     (raise (cdr res))
                     (apply values (cdr res))))
               (lambda (next-eng)
                 (error 'budget "Evaluation exceeded time budget")))))))))
