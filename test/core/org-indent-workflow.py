# SPDX-License-Identifier: GPL-3.0-or-later
"""Check physical Org indentation independently of virtual prefixes."""
from pathlib import Path
import os
from tempfile import TemporaryDirectory

from editor_pty import editor, undo
from org_upstream import mx, reference_edits


def forms(source, kind, policy):
    var = "'headline-data" if policy == "headline-data" else policy
    op = {"region": "org-indent-region 1 (point-max)", "unindent": "org-unindent-buffer"}.get(kind, "org-indent-" + kind)
    return source, f"(let ((org-adapt-indentation {var})) ({op}))"


# Full documents and caret positions from GNU ELPA Org 9.8.13.
fixtures = [
    ('* H\n  |one\n', 'line', 'nil', '* H\n|one\n'),
    ('* H\n  one\n |  two\n', 'line', 'nil', '* H\n  one\n  |two\n'),
    ('* H\n  one\n\n  |  next\n', 'line', 'nil', '* H\n  one\n\n  |next\n'),
    ('* H\n  - item\n  |    text\n', 'line', 'nil', '* H\n  - item\n    |text\n'),
    ('  - one\n  | - two\n', 'line', 'nil', '  - one\n  | - two\n'),
    ('  - one\n  - two\n|', 'line', 'nil', '  - one\n  - two\n    |'),
    ('  #+begin_quote\n   |  inside\n  #+end_quote\n', 'line', 'nil', '  #+begin_quote\n  |inside\n  #+end_quote\n'),
    ('  #+begin_src python\n  if True:\n  |pass\n#+end_src\n', 'line', 'nil', '  #+begin_src python\n    if True:\n      |pass\n#+end_src\n'),
    ('* H\n    :PROPERTIES:\n  :A: |x\n    :END:\n  body\n', 'line', 'nil', '* H\n    :PROPERTIES:\n    :A: |       x\n    :END:\n  body\n'),
    ('*** H\n  :PROPERTIES:\n|:END:\n', 'line', 'nil', '*** H\n  :PROPERTIES:\n  |:END:\n'),
    ('*** H\n|', 'line', 'nil', '*** H\n|'),
    ('*** H\n|  body', 'line', 'nil', '*** H\n|body'),
    ('   |text\n', 'line', 'nil', '|text\n'),
    ('   脚本\n  |   text\n', 'line', 'nil', '   脚本\n   |text\n'),
    ('* H\n :LOGBOOK:\n  |:END:\n', 'line', 'nil', '* H\n :LOGBOOK:\n |:END:\n'),
    ('* H\n   one\n|    \n', 'line', 'nil', '* H\n   one\n   |\n'),
    ('[fn:1] Note\n |    more\n', 'line', 'nil', '[fn:1] Note\n|more\n'),
    ('* H\n  |one\n', 'line', 't', '* H\n  |one\n'),
    ('  #+begin_src python\n  if True:\n  |pass\n#+end_src\n', 'line', 't', '  #+begin_src python\n    if True:\n      |pass\n#+end_src\n'),
    ('*** H\n  :PROPERTIES:\n|:END:\n', 'line', 't', '*** H\n  :PROPERTIES:\n  |:END:\n'),
    ('*** H\n|', 'line', 't', '*** H\n    |'),
    ('*** H\n|  body', 'line', 't', '*** H\n    |body'),
    ('|* H\n  one\n   two\n\n   next\n', 'region', 'nil', '|* H\none\ntwo\n\nnext\n'),
    ('|* H\n  one\n   two\n\n   next\n', 'region', 't', '|* H\n  one\n  two\n\n  next\n'),
    ('|* H\n  one\n   two\n\n   next\n', 'region', 'headline-data', '|* H\n  one\n  two\n\n  next\n'),
    ('|* H\n    :PROPERTIES:\n  :A: x\n   :LONGERPROP:  y   \n    :END:\n  body\n', 'region', 'nil', '|* H\n:PROPERTIES:\n:A:        x\n:LONGERPROP: y\n:END:\nbody\n'),
    ('|* H\n    :PROPERTIES:\n  :A: x\n   :LONGERPROP:  y   \n    :END:\n  body\n', 'region', 't', '|* H\n  :PROPERTIES:\n  :A:        x\n  :LONGERPROP: y\n  :END:\n  body\n'),
    ('|* H\n    :PROPERTIES:\n  :A: x\n   :LONGERPROP:  y   \n    :END:\n  body\n', 'region', 'headline-data', '|* H\n  :PROPERTIES:\n  :A:        x\n  :LONGERPROP: y\n  :END:\nbody\n'),
    ('|* H\n  SCHEDULED: <2026-12-21 Mon>\n  :PROPERTIES:\n   :X: y\n     :END:\n\n   text\n', 'region', 'nil', '|* H\nSCHEDULED: <2026-12-21 Mon>\n:PROPERTIES:\n:X:        y\n:END:\n\ntext\n'),
    ('|* H\n  SCHEDULED: <2026-12-21 Mon>\n  :PROPERTIES:\n   :X: y\n     :END:\n\n   text\n', 'region', 't', '|* H\n  SCHEDULED: <2026-12-21 Mon>\n  :PROPERTIES:\n  :X:        y\n  :END:\n\n  text\n'),
    ('|* H\n  SCHEDULED: <2026-12-21 Mon>\n  :PROPERTIES:\n   :X: y\n     :END:\n\n   text\n', 'region', 'headline-data', '|* H\n  SCHEDULED: <2026-12-21 Mon>\n  :PROPERTIES:\n  :X:        y\n  :END:\n\ntext\n'),
    ('|* H\n  - one\n      continuation\n    - second\n      more\n  - two\n\n   text\n', 'region', 'nil', '|* H\n- one\n  continuation\n  - second\n    more\n- two\n\n  text\n'),
    ('|* H\n  - one\n      continuation\n    - second\n      more\n  - two\n\n   text\n', 'region', 't', '|* H\n  - one\n    continuation\n    - second\n      more\n  - two\n\n    text\n'),
    ('|* H\n  - one\n      continuation\n    - second\n      more\n  - two\n\n   text\n', 'region', 'headline-data', '|* H\n  - one\n    continuation\n    - second\n      more\n  - two\n\n    text\n'),
    ('|  #+begin_quote\n     x\n   y\n  #+end_quote\n', 'region', 'nil', '|#+begin_quote\nx\ny\n#+end_quote\n'),
    ('|  #+begin_quote\n     x\n   y\n  #+end_quote\n', 'region', 't', '|#+begin_quote\nx\ny\n#+end_quote\n'),
    ('|  #+begin_quote\n     x\n   y\n  #+end_quote\n', 'region', 'headline-data', '|#+begin_quote\nx\ny\n#+end_quote\n'),
    ('|    #+begin_example\n      x\n        y\n    #+end_example\n', 'region', 'nil', '|#+begin_example\n  x\n    y\n#+end_example\n'),
    ('|    #+begin_example\n      x\n        y\n    #+end_example\n', 'region', 't', '|#+begin_example\n  x\n    y\n#+end_example\n'),
    ('|    #+begin_example\n      x\n        y\n    #+end_example\n', 'region', 'headline-data', '|#+begin_example\n  x\n    y\n#+end_example\n'),
    ('|  #+begin_src python\n    if True:\n       print(1)\n  #+end_src\n', 'region', 'nil', '|#+begin_src python\n  if True:\n     print(1)\n#+end_src\n'),
    ('|  #+begin_src python\n    if True:\n       print(1)\n  #+end_src\n', 'region', 't', '|#+begin_src python\n  if True:\n     print(1)\n#+end_src\n'),
    ('|  #+begin_src python\n    if True:\n       print(1)\n  #+end_src\n', 'region', 'headline-data', '|#+begin_src python\n  if True:\n     print(1)\n#+end_src\n'),
    ('|* Hi\n  para\n  :LOGBOOK:\n  - Note\n      body\n  :END:\n  rest\n', 'region', 'nil', '|* Hi\npara\n:LOGBOOK:\n- Note\n  body\n:END:\nrest\n'),
    ('|* Hi\n  para\n  :LOGBOOK:\n  - Note\n      body\n  :END:\n  rest\n', 'region', 't', '|* Hi\n  para\n  :LOGBOOK:\n  - Note\n    body\n  :END:\n  rest\n'),
    ('|* Hi\n  para\n  :LOGBOOK:\n  - Note\n      body\n  :END:\n  rest\n', 'region', 'headline-data', '|* Hi\n  para\n  :LOGBOOK:\n  - Note\n    body\n  :END:\n  rest\n'),
    ('|* H\n  one\n   two\n\n   next\n', 'unindent', 'nil', '|* H\none\n two\n\nnext\n'),
    ('|* H\n    :PROPERTIES:\n  :A: x\n   :LONGERPROP:  y   \n    :END:\n  body\n', 'unindent', 'nil', '|* H\n  :PROPERTIES:\n:A: x\n :LONGERPROP:  y   \n  :END:\nbody\n'),
    ('|* H\n  SCHEDULED: <2026-12-21 Mon>\n  :PROPERTIES:\n   :X: y\n     :END:\n\n   text\n', 'unindent', 'nil', '|* H\nSCHEDULED: <2026-12-21 Mon>\n:PROPERTIES:\n :X: y\n   :END:\n\ntext\n'),
    ('|* H\n  - one\n      continuation\n    - second\n      more\n  - two\n\n   text\n', 'unindent', 'nil', '|* H\n- one\n    continuation\n  - second\n    more\n- two\n\n text\n'),
    ('|  #+begin_quote\n     x\n   y\n  #+end_quote\n', 'unindent', 'nil', '|#+begin_quote\n   x\n y\n#+end_quote\n'),
    ('|    #+begin_example\n      x\n        y\n    #+end_example\n', 'unindent', 'nil', '|#+begin_example\n  x\n    y\n#+end_example\n'),
    ('|  #+begin_src python\n    if True:\n       print(1)\n  #+end_src\n', 'unindent', 'nil', '|#+begin_src python\n  if True:\n     print(1)\n#+end_src\n'),
    ('|* Hi\n  para\n  :LOGBOOK:\n  - Note\n      body\n  :END:\n  rest\n', 'unindent', 'nil', '|* Hi\npara\n:LOGBOOK:\n- Note\n    body\n:END:\nrest\n'),
    ('* H\n   |:PROPERTIES:\n  :A: x\n :END:\n', 'drawer', 'nil', '* H\n|:PROPERTIES:\n:A:        x\n:END:\n'),
    ('* H\n  |#+begin_src python\n    if True:\n        print(1)\n  #+end_src\n', 'block', 'nil', '* H\n|#+begin_src python\n  if True:\n      print(1)\n#+end_src\n'),
    ('* H\n |  #+begin_example -i\n      a\n     b\n   #+end_example\n', 'block', 'nil', '* H\n|#+begin_example -i\n      a\n     b\n#+end_example\n'),
    ('* H\n  |#+begin_example\n  a\n x\n #+end_example\n', 'block', 'nil', '* H\n|#+begin_example\na\nx\n#+end_example\n'),
    ('* H\n  |#+begin_src scheme\n(define (f x)\n(+ x 1))\n#+end_src\n', 'block', 'nil', '* H\n|#+begin_src scheme\n  (define (f x)\n    (+ x 1))\n#+end_src\n'),
    ('* H\n   |:LOGBOOK:\n  CLOCK: [2026-12-22 Tue 12:45]\n :END:\n', 'drawer', 'nil', '* H\n|:LOGBOOK:\nCLOCK: [2026-12-22 Tue 12:45]\n:END:\n'),
]

def options(policy):
    value = {"nil": "#f", "t": "#t", "headline-data": "'headline-data"}[policy]
    return ("(import (cf extensions)) (set-default! 'org-startup-folded 'showeverything) "
            "(set-default! 'org-startup-indented #f) "
            f"(set-default! 'org-adapt-indentation {value})")


with TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    path = root / "indent.org"
    if "ORG_SOURCE" in os.environ:
        references = reference_edits(root, [forms(*row[:3]) for row in fixtures])
        for row, expected in zip(fixtures, references):
            assert expected == row[-1], (row, expected)
    errors = []
    for i, (source, kind, policy, expected) in enumerate(fixtures):
        left, _, right = source.partition("|")
        with editor(path, left + right, options(policy)) as (send, check):
            command = {"region": b"\x18h\x1b\x1c", "unindent": mx("org-unindent-buffer")}.get(
                kind, mx("org-indent-" + kind))
            try:
                check(b"\x06" * len(left) + command + b"!", expected.replace("|", "!", 1))
            except AssertionError as e:
                errors.append((i, source, kind, policy, e.args))
    assert not errors, errors
    print("Element margins, list structure, drawers, preserved blocks and point matched", len(fixtures))

    for startup, width in [("indent", 0), ("noindent", 3)]:
        doc = f"#+STARTUP: {startup}\r\n** 标题\r\n    first\r\n   second\r\n"
        expected = doc.split("    first")[0] + " " * width + "first\r\n" + " " * width + "second\r\n"
        with editor(path, doc, options("t")) as (send, check):
            check(b"", doc)
            check(b"\x18h\x1b\x1c", expected)
            check(undo, doc)
    raw = "#+begin_src python\n  if x:\n      pass\n#+end_src\n"
    with editor(path, raw, options("nil") + " (set-default! 'org-src-content-indentation 3)") as (send, check):
        check(mx("org-indent-block"), raw.replace("  if", "   if").replace("      pass", "       pass"))
        check(undo, raw)
    with editor(path, raw, options("nil") + " (set-default! 'org-src-tab-acts-natively #f)") as (send, check):
        check(b"\x0e\x0e\t", raw)
    raw = "* H\n  * sub item\n      body\n"
    with editor(path, raw) as (send, check):
        check(b"\x18h\x1b\x1c", "* H\n * sub item\n   body\n")
        check(undo, raw)
    print("CRLF, visual-only startup margins, native TAB option and star-bullet guards passed")

    profile = options("nil") + " (mode-default! 'ocaml 'ocaml-indent-offset 3)"
    for language, before, after in [
        ("dune", "(library\n(name lib))\n", "  (library\n   (name lib))\n"),
        ("scribble", "@itemlist[\n@item{\n@tt|{\n   }\n}|\n}]\n",
         "  @itemlist[\n    @item{\n      @tt|{\n     }\n  }|\n  }]\n"),
        ("racket -i", "(module+ test\n#<<END\n\t[)\nEND\n(void))\n",
         "(module+ test\n  #<<END\n\t[)\nEND\n  (void))\n"),
        ("scheme", "(display \"line\n\t \n\tend\")\n",
         "  (display \"line\n  \t \n  \tend\")\n"),
        ("ocaml", "module M = struct\nlet x = {s|\n\t  raw\n|s}\nlet y =\n1\nend\n",
         "  module M = struct\n     let x = {s|\n  \t  raw\n  |s}\n     let y =\n        1\n  end\n"),
        ("cpp", "int main() {\nreturn 0;\n}\n", "  int main() {\n    return 0;\n  }\n"),
        ("python", "if ok:\n\tprint(1)\n", "  if ok:\n  \tprint(1)\n"),
    ]:
        def document(body):
            return f"#+begin_src {language}\n{body}#+end_src\n".replace("\n", "\r\n")
        with editor(path, document(before), profile) as (send, check):
            check(mx("org-indent-block"), document(after))
            check(undo, document(before))

    raw = '#+begin_src ocaml\nlet s = {tag|\n  \ttext\n|tag}\n#+end_src\n'
    with editor(path, raw, profile) as (send, check):
        check(b"\x0e\x0e\x00\x0e\x1b\x1c", raw)

    # An incomplete selection still needs the opener outside the
    # region. Never treat the 32K boundary as the end of a definition.
    notes = "    ; abcdefghi\n" * 3200
    src = "#+begin_src scheme\n  (define (run)\n" + notes + "x\n(done))\n#+end_src\n"
    with editor(path, src, profile) as (send, check):
        check(mx("org-indent-block"), src.replace("x\n(done)", "    x\n    (done)"))
        check(undo, src)
        # Select x and its line ending only.
        check(b"\x1b>" + b"\x10" * 3 + b"\x01\x00\x0e\x1b\x1c", src.replace("x\n", "    x\n"))
        check(undo, src)
    print("Embedded source modes preserved literals, tabs, margins and long prefixes")
