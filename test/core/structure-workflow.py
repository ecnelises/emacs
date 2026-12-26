# SPDX-License-Identifier: GPL-3.0-or-later
"""Balanced navigation and defun boundaries through the live command map."""
from pathlib import Path
from tempfile import TemporaryDirectory
from editor_pty import editor, undo


def cm(c):
    return bytes((27, ord(c) & 31))


def mx(name):
    return b"\x1bx" + name.encode() + b"\r"


first, last = b"\x1b<", b"\x1b>"
with TemporaryDirectory() as tmp:
    root = Path(tmp)

    def edit(before, keys, after, ext="scm"):
        with editor(root/("sample."+ext), before) as (_, check):
            check(keys, after)

    form = r'''(let ([x #\)]) #| a ( #| ) |# |# (display "a)b"))'''
    edit(form + "  tail", cm("f") + b"!", form + "!  tail")
    edit(form + "  tail", cm("k"), "  tail")
    edit(form, cm("k")+b"\x19", form)
    ignored = "#; '(define hidden [x #\\}]) "
    edit(ignored + "{foo bar} end", cm("f") + b"!", ignored + "{foo bar}! end")
    for literal in ('#rx#"[()]"', '#hash((key . "value"))', '#&[1 2]', '#vu8(0 1 2)'):
        edit(literal + " end", cm("f") + b"!", literal + "! end", "rkt")
    here = "#<<EOF\r\n) unmatched [\r\nEOF"
    edit(here + "\r\nnext", cm("f") + b"!", here + "!\r\nnext", "rkt")
    edit("{foo bar}", b"\x06" + mx("splice-form"), "foo bar")
    edit("{foo bar", last + b"\r", "{foo bar\n     ")
    edit("{define foo", last + b"\r", "{define foo\n  ", "rkt")
    edit("(foo #;ignored arg", last + b"\r", "(foo #;ignored arg\n               ")
    edit("(begin\r\n  #; {define hidden 2}\r\nx", b"\x0e\x0e\t", "(begin\r\n  #; {define hidden 2}\r\n  x")
    edit("one '(a b) 3", last + b"\x152" + cm("b") + b"!", "one !'(a b) 3")
    edit("(aa (bb cc))", cm("d") * 2 + cm("u") + b"!", "(aa !(bb cc))")
    edit("(aa (bb cc))", cm("d") * 2 + mx("up-list") + b"!", "(aa (bb cc)!)")
    edit("one (two [3]) xx", cm("n") + b"!", "one (two [3])! xx")
    edit("one (two [3]) xx", last + cm("p") + b"!", "one !(two [3]) xx")
    edit("one (two [3]) xx", cm("f") + cm("t"), "(two [3]) one xx")
    edit("(foo 1) 2", cm("@") + b"\x17", " 2")
    edit("a (b c)", last+mx("backward-kill-sexp"), "a ")
    s = "(define (a)\n  (+ 1 2))\n\n(define (b) 3)\n"
    edit(s, b"\x0e" + cm("a") + b"!", "!" + s)
    edit("(define (a)\n(+ 1 2))\n\n(define (b) 3)\n", cm("q"), s)
    edit("(define-values (a b)\n(values 1\n2))\n",
         b"\x18h" + cm("\\"), "(define-values (a b)\n  (values 1\n          2))\n", "rkt")
    edit("(module+ test\r\n(check-equal? x\r\n42))\r\n",
         b"\x18h\t", "(module+ test\r\n  (check-equal? x\r\n                42))\r\n", "rkt")
    edit(s, cm("e") + b"!", s.replace("\n\n", "\n!\n"))
    edit(s, b"\x0e" + cm("h") + b"\x17", "\n(define (b) 3)\n")
    edit(s, last+b"\x10\x18nd"+first+b"!\x18nw", s.replace("(define (b)", "!(define (b)"))
    c = 'int x;\n\nint foo(int a) {\n  return a; /* } */\n}\n\nvoid bar() {}\n'
    edit(c, b"\x0e"*3 + cm("a") + b"!", c.replace("int foo", "!int foo"), "c")
    edit(c, b"\x0e"*3 + cm("e") + b"!", c.replace("}\n\n", "}\n!\n"), "c")
    py = "def foo(x):\n    return x\n\ndef bar():\n    pass\n"
    edit(py, b"\x0e" + cm("e") + b"!", py.replace("\n\n", "\n!\n"), "py")
    ml = "let foo' n =\n  n + 1\n\nlet bar = foo' 1\n"
    edit(ml, b"\x0e" + cm("a") + b"!", "!" + ml, "ml")
    edit(ml, cm("e") + b"!", ml.replace("\n\n", "\n!\n"), "ml")
    edit("let f x =\nmatch x with\n| Some n -> n\n| None -> 0\n",
         b"\x18h" + cm("\\"), "let f x =\n  match x with\n  | Some n -> n\n  | None -> 0\n", "ml")
    with editor(root/"bad.scm", "(a]") as (send, check):
        send(cm("k"), b"Unbalanced expression")
        check(b"!", "!(a]")

    all_text = b"\x18h"
    edit("ccc\na\nbb\n", all_text + mx("sort-lines"), "a\nbb\nccc\n", "txt")
    edit("a 2\na 12\na 1", all_text+b"\x152"+mx("sort-numeric-fields"), "a 1\na 2\na 12", "txt")
    edit("a\nb\nb\na\n", all_text + mx("delete-duplicate-lines"), "a\nb\n", "txt")
    edit("name=foo\n甲=1\nx   =y\n", all_text + mx("align-regexp") + b"=\r", "name =foo\n甲   =1\nx    =y\n", "txt")
    edit("ab\r\ncd\r\n", b"\x0e\x18\x14", "cd\r\nab\r\n", "txt")
    edit("aa\n  bb\n", b"\x0e\x1b^", "aa bb\n", "txt")
    edit("keep1\ndrop\nkeep2\n", mx("keep-lines") + b"^keep\r", "keep1\nkeep2\n", "txt")
    edit("one two three\nfour\n\nnext\n", b"\x18f8\r\x1bq", "one two\nthree\nfour\n\nnext\n", "txt")
    edit(";; one two three\n;; four\n", b"\x18f11\r\x1bq", ";; one two\n;; three\n;; four\n")
    edit("甲乙丙丁戊己", b"\x18f6\r\x1bq", "甲乙丙\n丁戊己", "txt")
    edit("甲乙。Hello! Last", b"\x1be\x1be!", "甲乙。Hello!! Last", "txt")
    edit("one. Two.", b"\x1bk", " Two.", "txt")
    edit("", b"\x18f8\r"+mx("auto-fill-mode")+b"one two three ", "one two\nthree ", "txt")
    edit("", mx("define-global-abbrev")+b"btw\rby the way\r"+mx("abbrev-mode")+b"btw. btw ", "by the way. by the way ", "txt")
    edit("", mx("define-mode-abbrev")+b"btw\rby the way\rbtw\x18ae", "by the way", "txt")
