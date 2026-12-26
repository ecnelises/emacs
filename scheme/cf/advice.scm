;; SPDX-License-Identifier: GPL-3.0-or-later
;; Compose interactive Scheme commands inside their existing evaluation,
;; before the editor publishes pending edits, delegation or a process.
(library (cf advice)
  (export advice-add! advice-remove! advice-member? advice-list invoke-advised)
  (import (chezscheme) (cf scope))

  (define (advice-identifier? value)
    (and (symbol? value) (positive? (string-length (symbol->string value)))
         (for-all (lambda (c) (char>? c #\space)) (string->list (symbol->string value)))))
  (define (chain name)
    (cond ((assq name (runtime-ref 'advice)) => cdr) (else '())))
  (define (advice-list name)
    (unless (symbol? name) (error 'advice-list "Expected a command symbol"))
    (map (lambda (row) (list (car row) (cadr row) (caddr row))) (chain name)))
  (define (advice-member? name id)
    (unless (and (symbol? name) (symbol? id)) (error 'advice-member? "Expected command and advice symbols"))
    (and (assq id (chain name)) #t))
  (define (advice-remove! name id)
    (and (advice-member? name id)
         (begin (scope-binding! 'advice name id #f) #t)))
  (define (advice-add! name where id proc)
    (unless (and (advice-identifier? name) (advice-identifier? id) (memq where '(before after around)))
      (error 'advice-add! "Expected command, before/after/around and advice identifier symbols"))
    (unless (and (procedure? proc)
                 (bitwise-bit-set? (procedure-arity-mask proc) (if (eq? where 'around) 2 1)))
      (error 'advice-add! (if (eq? where 'around) "Expected (next ctx)" "Expected (ctx)")))
    ;; This table includes lazy package stubs. The stub calls the real
    ;; command using the original context, so the chain runs exactly once.
    (let ((s (symbol->string name)))
      (unless (exists (lambda (entry) (equal? s (vector-ref (car entry) 0))) (runtime-ref 'commands))
        (error 'advice-add! "Expected a registered Scheme extension command" name)))
    (scope-binding! 'advice name id
      (list id where (and (current-scope) (scope-name (current-scope))) (scope-procedure proc)))
    id)

  (define (around proc ctx inner)
    (let ((active? #f) (called? #f) (returned? #f))
      (define (next)
        (unless active? (error 'advice "Expired advice continuation"))
        (when called? (error 'advice "Advice may call next only once"))
        (set! called? #t)
        (let ((answer (inner)))
          (set! returned? #t)
          answer))
      (dynamic-wind
        (lambda () (set! active? #t))
        (lambda ()
          (let ((answer (proc next ctx)))
            ;; Catching the inner exception cannot publish its partial
            ;; inserts or staged settings as a successful command.
            (when (and called? (not returned?))
              (error 'advice "Advised command failed"))
            answer))
        (lambda () (set! active? #f)))))

  (define (invoke-advised name ctx invoke)
    ;; Take a single snapshot so changes made by advice affect the next
    ;; invocation. Each callback and the original retain their own scope.
    (let loop ((rows (chain name)))
      (if (null? rows) (invoke ctx)
          (let ((proc (cadddr (car rows))))
            (case (cadar rows)
              ((before) (proc ctx) (loop (cdr rows)))
              ((after) (let ((answer (loop (cdr rows)))) (proc ctx) answer))
              ((around) (around proc ctx (lambda () (loop (cdr rows)))))))))))
