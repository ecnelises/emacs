# SPDX-License-Identifier: GPL-3.0-or-later
"""Edit Org elements from the parent and return at the right scalar position."""
import os
from pathlib import Path
from tempfile import TemporaryDirectory
from editor_pty import editor, undo
from org_upstream import mx, reference_edits, upstream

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

    babel = b"\x03\x16"
    relay = babel+b"x"
    remote = b"\x03@"
    with editor(path, "#+begin_src python\n  print(41)\n#+end_src\n") as (send, check):
        send(relay, b"Key in source mode")
        check(b"\x04", "#+begin_src python\n  rint(41)\n#+end_src\n")
        check(undo, "#+begin_src python\n  print(41)\n#+end_src\n")
        send(b"\x1b<"+relay+b"\x07", b"Cancelled")
        send(b"\x1b<\x0e"+relay+b"\x05", b"Org source edit finished")
        check(b"!", "#+begin_src python\n  print(41)!\n#+end_src\n")
    source = "#+begin_src python :results output\n  print(1)\n#+end_src\n"
    with editor(path, source) as (send, check):
        send(edit + b"\x05\x022"+remote+b"e", b"Execute python")
        send(b"yes\r", b"Updated Org results")
        result = source.replace("(1)", "(12)")+"\n#+RESULTS:\n: 12\n"
        check(b"", result)
        send(edit, b"Continued Org source edit")
        check(b"3"+edit, result.replace("(12)", "(123)"))
        send(b"\x1b<"+babel+b"h", b"Babel bindings")
        send(b"remove-result\r", b"Removed Org results")
        check(undo, result.replace("(12)", "(123)"))
    with editor(path, source) as (send, check):
        send(edit+b"unused"+remote+b"\x07", b"Cancelled")
        check(abort, source)
    print("Source-mode keys, cancellation, remote execution and continuing after result edits passed")

    source = "#+begin_src c -i\nint main() {\nreturn 0;\n}\n#+end_src\n"
    with editor(path, source) as (send, check):
        check(b"\x0e\x0e"+relay+b"\t", source.replace("return 0;", "  return 0;"))
        check(undo, source)
    # The active Python mode can override the same physical chord as
    # the parent. The single-key operation must not inherit Org bindings.
    profile = """(import (cf extensions)) (mode-set-key! 'python "C-c j" 'delete-char)"""
    with editor(path, "#+begin_src python\n  ABC\n#+end_src\n", profile) as (send, check):
        check(relay+b"\x03j!", "!#+begin_src python\n  BC\n#+end_src\n")

    sample = r'''#+begin_src python
print("abc")
#+end_src
#+begin_src python :results output replace
print("中文")
#+end_src
#+begin_src sh :cache yes
echo 1
#+end_src
#+begin_src ruby :session test :results value table :exports both
a
#+end_src
#+name: xy
#+begin_src C :tangle hello.c :comments link
  int x;
#+end_src
#+begin_src scheme :results silent output
(+ 1 2)
#+end_src
#+begin_src js :var x=3
y=x
#+end_src
'''
    expected = [
        "725b061d6869619bd6ca14d02e93f9a11dc98879", "c6b65b04dc1739058fa553993d2e93ae50fe2253",
        "7d45797f8264441e55d83fb5f23667fe31a31d17", "987227f907906770695a664446544afe35e781b8",
        "b633afd59874f4798809a8a0231e2a805c3cd130", "a44b90d9ff7855bc9a5509561144b76fdde872ff",
        "a61eb844de0bb666ed06387d4e933529dae6d809",
    ]
    if "ORG_SOURCE" in os.environ:
        hashes = upstream(root, sample, r'(org-babel-map-src-blocks nil (princ (org-babel-sha1-hash)) (princ "\n"))')
        assert hashes.splitlines() == expected, hashes
    with editor(path, sample) as (send, check):
        for i, digest in enumerate(expected):
            send((babel+b"n" if i else b"")+babel+b"a", digest.encode())
        check(b"", sample)
    print("Generic block digests including CJK, header normalization, variables and source-mode TAB passed")
