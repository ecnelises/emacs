;; SPDX-License-Identifier: GPL-3.0-or-later
;; Compatibility display for Org's generic, data-only header expansion.
;; This does not decide whether cached code results can be reused.
(library (cf org-babel-digest)
  (export show-babel-digest)
  (import (chezscheme) (cf org-block) (only (cf org-outline) starts?))
  (define defaults
    '(("cache" . "no") ("exports" . "code") ("hlines" . "no") ("noweb" . "no")
      ("results" . "replace") ("session" . "none") ("tangle" . "no")))
  (define (literal x)
    (cond ((string? x) (with-output-to-string (lambda () (write x))))
          ((number? x) (number->string x))
          ((boolean? x) (if x "t" "nil"))
          ((vector? x) (format "(~a)" (block-join (map literal (vector->list x)) " ")))
          (else (error 'babel "Unsupported digest parameter"))))
  (define (normalize s)
    (list-sort string<?
      (remp (lambda (s) (member s '("replace" "silent" "none" "discard" "append" "prepend")))
            (block-words s))))
  (define (generic rows blocks b)
    (define h (block-headers rows b))
    (define results (normalize (block-param h "results" "replace")))
    (define body (block-expand rows blocks b 'execute))
    (define n (string-length body))
    (define params
      (cons (cons "result-type" (if (member "output" results) "output" "value"))
            (if (null? results) '()
                (list (cons "result-params" (literal (list->vector results)))))))
    (for-each
      (lambda (item)
        (let ((key (car item)) (value (cdr item)))
          (unless (or (equal? key "var") (assoc key params) (equal? value ""))
            (set! params
              (cons (cons key (literal (if (member key '("results" "exports"))
                                          (block-join (normalize value) " ") value))) params)))))
      (append h defaults))
    (set! params
      (append params (map (lambda (v) (cons "var" (format "(~a . ~a)" (car v) (literal (cdr v)))))
                          (block-vars rows h))))
    (string-append
      (block-join (map cdr (list-sort (lambda (a b) (string<? (car a) (car b))) params)) ":")
      "-" (if (and (> n 0) (char=? #\newline (string-ref body (- n 1)))) (substring body 0 (- n 1)) body)))
  (define (show-babel-digest ctx rows blocks b)
    (define text (generic rows blocks b))
    (define argv (cond ((file-exists? "/usr/bin/openssl") '("/usr/bin/openssl" "dgst" "-sha1" "-r"))
                       ((file-exists? "/usr/bin/shasum") '("/usr/bin/shasum" "-a" "1"))
                       (else (error 'babel "Install openssl or shasum in /usr/bin"))))
    (ctx 'process "Org block digest" "/" argv text 5000 4096 "Could not compute the Org block digest"
      (lambda (fresh output)
        (let ((value (and (>= (string-length output) 40) (substring output 0 40))))
          (unless (and value (for-all (lambda (c) (or (char<=? #\0 c #\9) (char<=? #\a c #\f)))
                                     (string->list value)))
            (error 'babel "Invalid digest response"))
          value))))
)
