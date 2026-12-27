;; SPDX-License-Identifier: GPL-3.0-or-later
;; Argument names for common forms, with an arity-only fallback from
;; the immutable Chez environment. Never load code from the buffer.
(library (cf eldoc-builtins)
  (export builtin-documentation racket-documentation-names)
  (import (chezscheme))

  (define common
    '("(define name expression)" "(define-values (name ...) expression)"
      "(define-syntax name transformer)" "(lambda formals body ...)"
      "(case-lambda [formals body ...] ...)" "(if test consequent alternate)"
      "(let ([name value] ...) body ...)" "(let* ([name value] ...) body ...)"
      "(letrec ([name value] ...) body ...)" "(let-values ([(name ...) value] ...) body ...)"
      "(cond [test body ...] ...)" "(case key [(datum ...) body ...] ...)"
      "(begin expression ...)" "(set! name value)" "(when test body ...)" "(unless test body ...)"
      "(and test ...)" "(or test ...)" "(not value)" "(parameterize ([parameter value] ...) body ...)"
      "(syntax-rules (literal ...) [pattern template] ...)"
      "(syntax-case expression (literal ...) [pattern template] ...)"
      "(with-syntax ([pattern expression] ...) body ...)"
      "(apply procedure argument ... last-list)" "(call-with-values producer consumer)"
      "(call/cc procedure)" "(call-with-current-continuation procedure)"
      "(dynamic-wind before thunk after)" "(values value ...)"
      "(map procedure list1 list ...)" "(for-each procedure list1 list ...)"
      "(filter predicate list)" "(append list ...)" "(reverse list)" "(length list)"
      "(list element ...)" "(list-ref list index)" "(list-tail list count)"
      "(cons first rest)" "(car pair)" "(cdr pair)" "(cadr pair)" "(caddr pair)"
      "(assoc key alist)" "(assq key alist)" "(member value list)" "(memq value list)"
      "(equal? a b)" "(eq? a b)" "(eqv? a b)" "(null? value)" "(pair? value)" "(list? value)"
      "(+ number ...)" "(- number number ...)" "(* number ...)" "(/ number number ...)"
      "(quotient dividend divisor)" "(remainder dividend divisor)" "(modulo dividend divisor)"
      "(abs number)" "(expt base exponent)" "(number->string number [radix])"
      "(string->number string [radix])" "(symbol->string symbol)" "(string->symbol string)"
      "(string-append string ...)" "(string-length string)" "(string-ref string index)"
      "(string-set! string index character)" "(make-string length [fill])"
      "(vector element ...)" "(vector-ref vector index)" "(vector-set! vector index value)"
      "(make-vector length [fill])" "(vector-length vector)" "(list->vector list)" "(vector->list vector)"
      "(display value [port])" "(write value [port])" "(newline [port])" "(read [port])"
      "(read-char [port])" "(write-char character [port])" "(open-input-string string)"
      "(get-output-string port)" "(call-with-input-file path procedure)"
      "(call-with-output-file path procedure)" "(printf format-string value ...)"
      "(fprintf port format-string value ...)" "(format format-string value ...)"
      "(box value)" "(unbox box)" "(set-box! box value)" "(void)"))
  (define chez
    '("(library name (export spec ...) (import spec ...) body ...)"
      "(import spec ...)" "(export spec ...)" "(include path)"
      "(define-record-type name clause ...)" "(define-condition-type name parent constructor predicate field ...)"
      "(guard (variable clause ...) body ...)" "(do ([name initial step] ...) (test result ...) body ...)"
      "(letrec* ([name value] ...) body ...)" "(let*-values ([(name ...) value] ...) body ...)"
      "(fold-left procedure initial list1 list ...)" "(fold-right procedure initial list1 list ...)"
      "(find predicate list)" "(exists predicate list1 list ...)" "(for-all predicate list1 list ...)"
      "(list-sort less? list)" "(substring string start end)"
      "(make-hashtable hash equivalent? [size])" "(hashtable-ref table key default)"
      "(hashtable-set! table key value)" "(hashtable-update! table key procedure default)"
      "(hashtable-contains? table key)" "(hashtable-delete! table key)"
      "(error who message irritant ...)" "(assertion-violation who message irritant ...)"
      "(make-parameter initial [filter])" "(foreign-procedure name (argument-type ...) result-type)"))
  (define racket
    '("(require spec ...)" "(provide spec ...)" "(module name language body ...)" "(module+ name body ...)"
      "(struct name (field ...) option ...)" "(define/contract name contract expression)"
      "(define-syntax-rule (name pattern ...) template)" "(λ formals body ...)"
      "(match value [pattern body ...] ...)" "(match-define pattern value)"
      "(for ([name sequence] ...) body ...)" "(for/list ([name sequence] ...) body ...)"
      "(for/fold ([acc initial] ...) ([name sequence] ...) body ...)"
      "(for/sum ([name sequence] ...) body ...)" "(for/hash ([name sequence] ...) body ...)"
      "(in-range [start] end [step])" "(in-list list)" "(in-vector vector [start end step])"
      "(in-hash hash)" "(in-naturals [start])" "(range [start] end [step])"
      "(foldl procedure initial list1 list ...)" "(foldr procedure initial list1 list ...)"
      "(add1 number)" "(sub1 number)" "(first list)" "(rest list)" "(empty? value)" "(cons? value)"
      "(hash key value ...)" "(hash-ref hash key [failure-result])" "(hash-set hash key value)"
      "(hash-set! hash key value)" "(hash-has-key? hash key)" "(hash-remove hash key)"
      "(string-join strings [separator])" "(string-split string [separator])" "(substring string start [end])"
      "(displayln value [port])" "(read-line [port mode])" "(void value ...)"
      "(check-equal? actual expected [message])" "(check-true value [message])"
      "(check-false value [message])" "(check-exn predicate thunk [message])"
      "(test-case name body ...)" "(with-handlers ([predicate handler] ...) body ...)"))

  (define (table rows)
    (let ((h (make-hashtable string-hash string=?)))
      (for-each
        (lambda (s)
          (let loop ((i 1))
            (if (memv (string-ref s i) '(#\space #\)))
                (hashtable-set! h (substring s 1 i) s)
                (loop (+ i 1))))) rows)
      h))
  (define scheme-docs (delay (table (append common chez))))
  (define racket-docs (delay (table (append common racket))))
  (define racket-documentation-names
    (delay (vector->list (hashtable-keys (force racket-docs)))))

  ;; The source name is never interned. Look up only bindings that were
  ;; already present when Chez initialized its Scheme environment.
  (define procedures
    (delay
      (let ((env (scheme-environment)) (h (make-hashtable string-hash string=?)))
        (for-each
          (lambda (name)
            (when (top-level-bound? name env)
              (let ((v (top-level-value name env)))
                (when (procedure? v)
                  (hashtable-set! h (symbol->string name) (procedure-arity-mask v))))))
          (environment-symbols env))
        h)))
  (define (arity name mask)
    (let loop ((n 0) (bits mask) (acc ""))
      (cond ((zero? bits) (format "~a    arity ~a" name acc))
            ((= bits -1) (format "~a    arity ~a~a~a+" name acc (if (string=? acc "") "" ", ") n))
            (else
             (loop (+ n 1) (bitwise-arithmetic-shift-right bits 1)
                   (if (even? bits) acc
                       (string-append acc (if (string=? acc "") "" ", ") (number->string n))))))))

  (define (builtin-documentation mode name)
    (case mode
      ((scheme)
       (or (hashtable-ref (force scheme-docs) name #f)
           (let ((mask (hashtable-ref (force procedures) name #f)))
             (and mask (arity name mask)))))
      ((racket) (hashtable-ref (force racket-docs) name #f))
      (else #f))))
