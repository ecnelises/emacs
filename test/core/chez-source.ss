;; SPDX-License-Identifier: GPL-3.0-or-later
(import (chezscheme))
(library-directories (cons (cadr (command-line)) (library-directories)))
(import (cf source) (cf org-archive) (cf org-outline))
(define (check ok . values) (unless ok (apply error 'source "unexpected source index" values)))
(let ((s "😀 '(define hello 1) (quote (hello)) ; (define (fake) hello)\n(define-syntax hello (syntax-rules ()))\n(define (世界 x) (hello #\\) x))\n#| #| (define hidden 0) |# |#\n\"(hello)\""))
  (let-values (((defs refs issue) (scheme-index s "hello")))
    (check (not issue) issue)
    (check (equal? (map cdr defs) '("hello" "世界")) defs)
    (check (= (length refs) 2) refs)
    (for-each (lambda (offset) (check (equal? (source-name-at s offset) "hello"))) refs)))
(for-each
  (lambda (s where)
    (let-values (((defs refs issue) (scheme-index s #f)))
      (check (and issue (= (car issue) where)) s issue)))
  '("(\n]" "😀(let" "a \"b" "#|x" "|name" "#;" "#\\") '(2 1 2 0 0 0 0))
(let ((dir (path-build (cadr (command-line)) "cf")))
  (for-each
    (lambda (file)
      (when (equal? "sls" (path-extension file))
        (let* ((s (call-with-input-file (path-build dir file) get-string-all)))
          (let-values (((defs refs issue) (scheme-index s #f)))
            (check (and (pair? defs) (not issue)) file issue)))))
    (directory-list dir)))
;; Archive dating is driven by metadata of this heading alone.
(define now (make-date 0 0 0 12 14 3 2032 0))
(for-each
  (lambda (metadata expected)
    (let* ((s (string-append "* TODO Parent\n**** Child\n" metadata
                             "Body [2023-09-28]\n***** Nested\nCLOSED: [2018-01-04]"))
           (old "* 2028\n** 2028 April\n* 2029\n"))
      (let-values (((a b title result) (org-archive-plan s 20 old now)))
        (check (and (= a 14) (= b (string-length s)) (equal? title expected)
                    (find-string result ":PATH: Parent\n" 0)
                    (find-string result "**** Nested\n" 0)
                    (find-string result "*** Child\n" 0))
               expected result))))
  '("DEADLINE: <2028-11-03 Fri> CLOSED: [2028-02-29 Tue 11:01]\n"
    "SCHEDULED: <2020-05-01> DEADLINE: <2028-06-10>\n"
    ":PROPERTIES:\n:DATE: [2027-12-09]\n:END:\n"
    "SCHEDULED: <2026-01-06>\n" "CLOSED: [2026-02-29]\n" "")
  '("2028 February" "2028 June" "2027 December" "2032 March" "2032 March" "2032 March"))
(display "Scheme and Org source checks passed\n")
