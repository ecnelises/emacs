;; SPDX-License-Identifier: GPL-3.0-or-later
;; Sharing form names keeps completion, indentation and indexing in sync.
(library (cf scheme-forms)
  (export scheme-form racket-completions)
  (import (chezscheme))
  (define common
    '((name "define" "define-syntax" "define-condition-type" "define-enumeration"
            "define-syntax-rule" "define/contract")
      (names-list "define-values" "define-syntaxes")
      (record "define-record-type")
      (quoted "quote" "quasiquote" "syntax" "quasisyntax")
      (body "begin" "case" "case-lambda" "cond" "delay" "do" "guard" "lambda"
            "let" "let*" "let-values" "let*-values" "letrec" "letrec*" "letrec-values"
            "let-syntax" "letrec-syntax" "parameterize" "syntax-case" "syntax-rules"
            "unless" "when" "with-syntax")
      (keyword "and" "else" "if" "not" "or" "raise" "set!" "unquote" "unquote-splicing" "unsyntax"
               "unsyntax-splicing" "=>" "...")))
  (define chez-forms
    '((name "define-library" "define-property" "define-ftype" "define-integrable")
      (record "define-record")
      (body "library" "module" "rec" "fluid-let" "trace-lambda" "syntax-case*"
            "cond-expand" "with-implicit")
      (keyword "import" "export" "include" "include-ci" "include-library-declarations"
               "only" "except" "prefix" "rename" "identifier-syntax" "meta" "indirect-export")))
  (define racket-forms
    '((name "define:" "define-for-syntax" "define/match" "define/public" "define/private"
            "define/override" "define/augment" "define/pubment" "define-simple-macro"
            "define-syntax-parser" "define-syntax-class" "define-splicing-syntax-class"
            "define-struct" "define-struct/contract" "define-type" "define-predicate"
            "define-match-expander" "define-unit" "define-signature" "define-unit/contract"
            "struct" "struct:" "struct/contract" "module" "module+" "module*")
      (simple "match-define")
      (names-list "define-values-for-syntax" "define-syntaxes-for-syntax" "define-values:")
      (body "begin0" "begin-for-syntax" "case-lambda:" "class" "class*"
            "contract-out" "for" "for*" "for/and" "for/first" "for/fold" "for/foldr"
            "for/hash" "for/hasheq" "for/hasheqv" "for/last" "for/list" "for/lists"
            "for/or" "for/product" "for/set" "for/sum" "for/vector" "for*/and"
            "for*/first" "for*/fold" "for*/hash" "for*/last" "for*/list" "for*/or"
            "for*/product" "for*/set" "for*/sum" "for*/vector" "lambda:" "λ" "let/ec"
            "let/cc" "letrec-syntaxes+values" "local" "match" "match*"
            "match-define-values" "match-lambda" "match-lambda*" "match-lambda**"
            "match-let" "match-let*" "match-letrec" "match-let-values" "parameterize*"
            "provide" "require" "syntax-parse" "syntax-parser" "syntax-id-rules"
            "test-begin" "test-case" "test-suite" "unit" "with-handlers" "with-handlers*"
            "with-continuation-mark" "with-syntax*")
      (keyword "#lang" "#reader" "#%app" "#%module-begin" "#%datum" "false" "true"
               "all-defined-out" "all-from-out" "except-in" "except-out" "for-label"
               "for-meta" "for-syntax" "for-template" "only-in" "prefix-in" "prefix-out"
               "rename-in" "rename-out" "set!-values" "struct-out")))
  (define (forms rows)
    (let ((table (make-hashtable string-hash string=?)))
      (for-each
        (lambda (row)
          (for-each (lambda (word) (hashtable-set! table word (car row))) (cdr row)))
        (append common rows))
      table))
  (define scheme-table (forms chez-forms))
  (define racket-table (forms racket-forms))
  (define (scheme-form mode word)
    (hashtable-ref (if (eq? mode 'racket) racket-table scheme-table) word #f))
  (define racket-completions
    (list-sort string<?
      (append (vector->list (hashtable-keys racket-table))
              '("add1" "append" "apply" "box" "call-with-input-file" "call-with-output-file"
                "call-with-values" "car" "cdr" "check-equal?" "check-exn" "check-false"
                "check-true" "cons" "cons?" "current-directory" "display" "displayln"
                "empty" "empty?" "equal?" "error" "filter" "first" "flatten" "foldl"
                "foldr" "format" "hash" "hash-ref" "hash-set" "in-hash" "in-list"
                "in-naturals" "in-range" "in-string" "in-vector" "length" "list"
                "list-ref" "list?" "map" "newline" "null?" "number?" "printf"
                "range" "read" "read-line" "rest" "reverse" "string-append" "string-join"
                "string-split" "string?" "sub1" "substring" "symbol?" "values" "vector"
                "vector-ref" "void" "write")))))
