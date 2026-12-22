# SPDX-License-Identifier: GPL-3.0-or-later
"""Edit Org elements from the parent and return at the right scalar position."""
import os
from pathlib import Path
from tempfile import TemporaryDirectory
from editor_pty import editor, undo
from org_upstream import mx, reference_edits

edit = b"\x03'"
abort = b"\x03\x0b"
cases = [
    ("|#+begin_src python\n    x\n      y\n#+end_src\n", "#+begin_src python\n  X|x\n    y\n#+end_src\n"),
    ("#+begin_src python -i\n    x|\n      y\n#+end_src\n", "#+begin_src python -i\n    xX|\n      y\n#+end_src\n"),
    ("#+begin_example\nab|c\n#+end_example\n", "#+begin_example\n  abX|c\n#+end_example\n"),
    ("#+begin_comment\nab|c\n#+end_comment\n", "#+begin_comment\nabX|c\n#+end_comment\n"),
    ("#+begin_export html\nab|c\n#+end_export\n", "#+begin_export html\nabX|c\n#+end_export\n"),
    ("|  #+begin_export html\n    x\n      y\n  #+end_export\n", "  #+begin_export html\n  X|x\n    y\n  #+end_export\n"),
    ("  : a|bc\n  : def\n", "  : aX|bc\n  : def\n"),
    ("X src_python[:tangle no]{a|bc} Z\n", "X src_python[:tangle no]{aX|bc} Z\n"),
    ("* A\nx $ab|c$ y\n", "* A\nx $abX|c$ y\n"),
    ("\\begin{equation}\nab|c\n\\end{equation}\n", "\\begin{equation}\nabX|c\n\\end{equation}\n"),
    ("a [fn:|id] z\n\n[fn:id] foot text\n", "a [fn:|id] z\n\n[fn:id] Xfoot text\n"),
    ("a [fn:id:fo|ot] z\n", "a [fn:id:Xfo|ot] z\n"),
]


def at(text):
    return b"\x06" * text.index("|")


with TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    path = root / "areas.org"
    if "ORG_SOURCE" in os.environ:
        result = reference_edits(root,
            [(src, '(progn (org-edit-special) (insert "X") (org-edit-src-exit))') for src, _ in cases],
            "(setq org-src-window-setup 'current-window)")
        assert result == [v for _, v in cases], result
    for src, expected in cases:
        with editor(path, src.replace("|", "")) as (send, check):
            send(at(src) + edit, b"Edit source.")
            send(b"X" + edit, b"Org source edit finished")
            check(b"?", expected.replace("|", "?"))
            check(undo + undo, src.replace("|", ""))
    print(f"Special edit text and point passed for {len(cases)} cases")

    raw = "#+begin_src python :results output\n    print('ok')\n#+end_src\n"
    switch = b"\x18b"
    with editor(path, raw) as (send, check):
        send(edit + b"temp" + switch + b"areas.org\r", b"1/2")
        send(mx("org-edit-src-continue"), b"Continued Org source edit")
        send(switch + b"areas.org\r", b"1/2")
        send(b"\x1b>fresh\n" + switch + b"*Org Src python*\r", b"2/2")
        send(edit, b"Org source closed, changed or narrowed")
        send(abort, b"Org source edit cancelled")
        check(b"", raw + "fresh\n")
    extra = "(import (cf extensions)) (set-default! 'org-edit-src-content-indentation 3)"
    with editor(path, raw, extra) as (send, check):
        check(edit + b"# test\n" + edit, raw.replace("    print", "   # test\n   print"))
        send(b"\x03\x16eyes\r", b"Updated Org results")
        check(b"", "#+begin_src python :results output\n   # test\n   print('ok')\n#+end_src\n\n#+RESULTS:\n: ok\n")
    inline = "src_python{{1: 'a'}} end\n"
    with editor(path, inline) as (send, check):
        send(edit, b"Edit source.")
        send(b"\x05\x7f" + edit, b"Unbalanced inline source braces")
        check(abort, inline)
        check(edit + b"  x\n " + edit, "src_python{x {1: 'a'}} end\n")
    print("Source continuation, stale refusal, indentation, execution and inline delimiters passed")

    split = b"\x03\x16d"
    select = b"\x1b>\x00\x1b<"
    structural = [
        ("* H\n#+begin_src python\n   val\n   |f()\n#+end_src\n", split,
         "(org-babel-demarcate-block)",
         "* H\n#+begin_src python\n  val\n#+end_src\n\n|#+begin_src python\n  f()\n#+end_src\n"),
        ("#+name: foo\n#+begin_src python\none\n|two\n#+end_src\n", split,
         "(org-babel-demarcate-block)",
         "#+name: foo\n#+begin_src python\n  one\n#+end_src\n\n|#+begin_src python\n  two\n#+end_src\n"),
        ("* H\n#+BEGIN_SRC python :results value\na\n|b\n#+END_SRC\n", b"\x15"+split,
         "(org-babel-demarcate-block '(4))",
         "* H\n#+BEGIN_SRC python :results value\n  a\n#+END_SRC\n* \n|#+BEGIN_SRC python :results value\n  b\n#+END_SRC\n"),
        ("#+begin_src python\nfoo |bar\n#+end_src\n", split, "(org-babel-demarcate-block)",
         "#+begin_src python\n  foo \n#+end_src\n\n|#+begin_src python\n  bar\n#+end_src\n"),
        ("#+begin_src python\na\n|b\nc\n#+end_src\n", b"\x00\x0e" + split,
         "(progn (push-mark (+ 2 (point)) t t) (org-babel-demarcate-block))",
         "#+begin_src python\n  a\n#+end_src\n\n#+begin_src python\n  b\n#+end_src\n\n|#+begin_src python\n  c\n#+end_src\n"),
        ("|a\nb\n", select + split + b"python\r",
         "(progn (push-mark (point-max) t t) (org-babel-demarcate-block))",
         "#+begin_src python|\na\nb\n#+end_src\n"),
        ("#+begin_src python\nx\n#+end_src\n\n|\n", split,
         "(org-babel-demarcate-block)",
         "#+begin_src python\nx\n#+end_src\n\n#+begin_src python|\n#+end_src\n\n"),
        ("* A\n|src_python{1+1} {{{results(=2=)}}}!\n", mx("org-babel-remove-inline-result"),
         "(org-babel-remove-inline-result)", "* A\n|src_python{1+1}!\n"),
        ("|* A\n#+foo: b\n,,* hi\n", select + mx("org-escape-code-in-region"),
         "(org-escape-code-in-region (point) (point-max))", "|,* A\n,#+foo: b\n,,,* hi\n"),
        ("|,* A\n,#+foo: b\n,,,* hi\n", select + mx("org-unescape-code-in-region"),
         "(org-unescape-code-in-region (point) (point-max))", "|* A\n#+foo: b\n,,* hi\n"),
        ("|first\nsecond\n", select + mx("org-babel-examplify-region"),
         "(org-babel-examplify-region (point) (point-max))", "|: first\n: second\n"),
    ]
    if "ORG_SOURCE" in os.environ:
        results = reference_edits(root, [(raw, form) for raw, _, form, _ in structural],
            """(setq transient-mark-mode t) (fset 'completing-read (lambda (&rest _) "python"))""")
        for result, (raw, _, form, expected) in zip(results, structural):
            assert result == expected, (raw, form, result, expected)
    for raw, keys, form, expected in structural:
        with editor(path, raw.replace("|", "")) as (send, check):
            check(at(raw) + keys + b"?", expected.replace("|", "?"))
            check(undo + undo, raw.replace("|", ""))
    print(f"Split, wrap, quote and inline result edits matched for {len(structural)} documents")
