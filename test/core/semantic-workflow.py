# SPDX-License-Identifier: GPL-3.0-or-later
"""Resolve Scheme bindings in an actual terminal session, without evaluating source."""
from pathlib import Path
from tempfile import TemporaryDirectory
from editor_pty import editor, undo, redo, cancel, scheme

definition, references, rename = (b"\x03z" + suffix for suffix in (b"d", b"r", b"n"))
accept = b"\x0e\r"


def check(marked, *steps, expect=None):
    """Use @ to locate point in a fixture. Every scenario has fresh state."""
    left, right = marked.split("@")
    source = left + right
    with TemporaryDirectory() as tmp:
        with editor(Path(tmp, "例.scm"), source) as (send, saved):
            cursor = b"\x06" * len(left)
            for keys, marker in steps:
                send(cursor + keys, marker)
                cursor = b""
            saved(b"", source if expect is None else expect)


# Skip comments, strings, quotes and vector literals. A let initializer sees
# the outer binding. Both matches of the inner x must remain unchanged.
doc = ('(define (f @x) ; x\n  (list x "x" #;x #| x #| x |# |# \'x (quote x) #(x) #\\x\n'
       '        (let ([x (+ x 1)]) (* x x)) x))')
after = ('(define (f 变量) ; x\n  (list 变量 "x" #;x #| x #| x |# |# \'x (quote x) #(x) #\\x\n'
         '        (let ([x (+ 变量 1)]) (* x x)) 变量))')
review = (rename + "变量\r".encode(), b"Review local rename")
commit = (accept, b"Renamed 4 occurrences")
check(doc, review, (b"\r", b"Rename cancelled"))
check(doc, review, commit, (undo, b"Chez - "))
check(doc, review, commit, (undo, b"Chez - "), (redo, b"Chez *"), expect=after)

# Jump from a use to its inner binding, and pick a specific use by row.
check("(define (f x) (let ([x 1]) (+ @x x)))", (definition, b"Local definition"),
      (b"NEW", b"Chez *"), expect="(define (f x) (let ([NEWx 1]) (+ x x)))")
check("(lambda (@x)\n  (+ x\n     x))", (references, b"Local references 1/3"),
      (b"3:6\r", b"Local reference"), (b"NEW", b"Chez *"),
      expect="(lambda (x)\n  (+ x\n     NEWx))")


def change(marked, n, expected):
    check(marked, (rename + b"result\r", b"Review local rename"),
          (accept, f"Renamed {n} occurrences".encode()), expect=expected)


change("(let* ([x 1] [y @x] [x (+ x y)]) (* x y))", 3,
       "(let* ([result 1] [y result] [x (+ result y)]) (* x y))")
change("(letrec ([f (lambda () (g))] [g (lambda () (@f))]) (g))", 2,
       "(letrec ([result (lambda () (g))] [g (lambda () (result))]) (g))")
change("(let @loop ([n 5]) (if (zero? n) 1 (* n (loop (- n 1)))))", 2,
       "(let result ([n 5]) (if (zero? n) 1 (* n (result (- n 1)))))")
change("(define (f x) (define (go y) (+ y x)) (map @go (list x)))", 2,
       "(define (f x) (define (result y) (+ y x)) (map result (list x)))")
change("(case-lambda [(x) x] [(x . xs) (cons x @xs)])", 2,
       "(case-lambda [(x) x] [(x . result) (cons x result)])")
change("(let-values ([(a @b) (values 1 2)]) (case a [(b) b] [else 0]))", 2,
       "(let-values ([(a result) (values 1 2)]) (case a [(b) result] [else 0]))")
change("(library (x) (export f) (import (chezscheme))\n (define (f 字) (list @字 |字|)))", 3,
       "(library (x) (export f) (import (chezscheme))\n (define (f result) (list result result)))")

# Simulate both directions of capture, including an originally free name.
for form in ("(lambda (@x) (lambda (y) (+ x y)))", "(lambda (@x) (+ x y))",
             "(let ([y 3]) (lambda (@x) (+ x y)))"):
    check(form, (rename + b"y\r", b"Rename would capture"))
check("(lambda (@x y) y)", (rename + b"y\r", b"Duplicate binding"))
for bad in (b"let", b"1", b"foo bar", b"(list)", b"....;x"):
    check("(lambda (@x) x)", (rename + bad + b"\r", b"Expected one plain Scheme identifier"))
check("(lambda (@x) x", (definition, b"Unbalanced Scheme form"))
check("(lambda (x) '(@x))", (definition, b"No local binding"))
for form in ("(lambda (@x) (macro x))", "(lambda (@x) (let-syntax () x))",
             "(define-syntax bad (syntax-rules () [(_ @x) x]))"):
    check(form, (rename, b"Unsupported syntax"))

# Extra lexical regions. Guard clauses alone see the exception name.
change("(lambda (e) (guard (@e [else e]) (list e)))", 2,
       "(lambda (e) (guard (result [else result]) (list e)))")
change("(lambda (i) (do ([@i i (+ i 1)]) ((= i 5) i) (display i)))", 5,
       "(lambda (i) (do ([result i (+ result 1)]) ((= result 5) result) (display result)))")
change("(define (f . @args) (apply + args))", 2, "(define (f . result) (apply + result))")
change("(let*-values ([(@x y) (values 0 1)] [(z) x]) (list x y z))", 3,
       "(let*-values ([(result y) (values 0 1)] [(z) result]) (list result y z))")
check("(define-syntax list (syntax-rules () [(_ a) 'a])) (lambda (@x) (list x))",
      (rename, b"Unsupported syntax"))
check("(lambda (x) @x)", (rename + b"(", b"Rename x to: "), (b"\r", b"Expected one plain"))
check("(lambda (x) @x)", (rename + b"y\r", b"Review local rename"), (cancel, b"Cancelled"))

# Exercise a real procedure in a copy of the editor. Imported editor API
# calls can participate without loading additional modules from disk.
with TemporaryDirectory() as tmp:
    original = (scheme / "cf" / "editor.scm").read_text()
    expected = original.replace("(editor-query view op . args)", "(editor-query doc op . args)")
    expected = expected.replace("(apply editor-request view op args)", "(apply editor-request doc op args)")
    assert original != expected
    with editor(Path(tmp, "editor.scm"), original) as (send, saved):
        send(b"\x13editor-query view\r" + rename + b"doc\r", b"Review local rename")
        send(accept, b"Renamed 2 occurrences")
        saved(b"", expected)
