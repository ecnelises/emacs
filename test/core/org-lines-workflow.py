# SPDX-License-Identifier: GPL-3.0-or-later
"""Compare RET, C-j and M-^ around Org titles, lists and source blocks."""
from pathlib import Path
import os
from tempfile import TemporaryDirectory

from editor_pty import editor, undo
from org_upstream import reference_edits


def forms(source, op):
    extra = {"adapt": "(org-adapt-indentation t)", "keep": "(org-auto-align-tags nil)"}.get(op, "")
    action = {"join": "(org-delete-indentation)", "next": "(org-delete-indentation t)",
              "raw": "(org-return-and-maybe-indent)"}.get(op, "(call-interactively 'org-return)")
    return source, f"(let ((org-tags-column -25) {extra}) {action})"


# Full documents and caret positions from GNU ELPA Org 9.8.13.
fixtures = [
    ('#+begin_src python|\nprint(1)\n#+end_src\n', 'ret', '#+begin_src python\n  |\n  print(1)\n#+end_src\n'),
    ('#+begin_src text\nhi|there\n#+end_src\n', 'ret', '#+begin_src text\n  hi\n  |there\n#+end_src\n'),
    ('#+begin_src python\nif True:|\n#+end_src\n', 'ret', '#+begin_src python\n  if True:\n      |\n#+end_src\n'),
    ('* H|', 'ret', '* H\n|'),
    ('* H|', 'raw', '* H\n|'),
    ('* H|\n', 'ret', '* H\n|\n'),
    ('* H|\n', 'raw', '* H\n|\n'),
    ('*** H|', 'ret', '*** H\n|'),
    ('*** H|', 'raw', '*** H\n|'),
    ('* TODO H|', 'ret', '* TODO H\n|'),
    ('* TODO H|', 'raw', '* TODO H\n|'),
    ('* |TODO H', 'ret', '* TODO H\n|'),
    ('* |TODO H', 'raw', '* TODO H\n|'),
    ('* Head|ing :tag:', 'ret', '* Head              :tag:\n|ing'),
    ('* Head|ing :tag:', 'raw', '* Head              :tag:\n|ing'),
    ('  text|', 'ret', '  text\n  |'),
    ('  text|', 'raw', '  text\n|'),
    ('  text|   after', 'ret', '  text\n  |after'),
    ('  text|   after', 'raw', '  text\n|   after'),
    ('   |note', 'ret', '\n|note'),
    ('   |note', 'raw', '   \n|note'),
    ('- one|', 'ret', '- one\n  |'),
    ('- one|', 'raw', '- one\n|'),
    ('  1. [ ] hello|', 'ret', '  1. [ ] hello\n     |'),
    ('  1. [ ] hello|', 'raw', '  1. [ ] hello\n|'),
    ('  - |one', 'ret', '  -\n    |one'),
    ('  - |one', 'raw', '  - \n|one'),
    ('  - |', 'ret', '  -\n    |'),
    ('  - |', 'raw', '  - \n|'),
    ('  - one\n    body|', 'ret', '  - one\n    body\n    |'),
    ('  - one\n    body|', 'raw', '  - one\n    body\n|'),
    ('* H\n :PROPERTIES:|\n :END:\n', 'ret', '* H\n :PROPERTIES:\n |\n :END:\n'),
    ('* H\n :PROPERTIES:|\n :END:\n', 'raw', '* H\n :PROPERTIES:\n|\n :END:\n'),
    ('  #+begin_src python\n    if x:|\n  #+end_src\n', 'ret', '  #+begin_src python\n    if x:\n        |\n  #+end_src\n'),
    ('  #+begin_src python\n    if x:|\n  #+end_src\n', 'raw', '  #+begin_src python\n    if x:\n|\n  #+end_src\n'),
    ('* Hi\n  :A: x|', 'ret', '* Hi\n  :A: x\n  |'),
    ('* Hi\n  :A: x|', 'raw', '* Hi\n  :A: x\n|'),
    ('* H\n   next|\n   \n', 'ret', '* H\n   next\n   |\n   \n'),
    ('* H\n   next|\n   \n', 'raw', '* H\n   next\n|\n   \n'),
    ('  * item|', 'ret', '  * item\n    |'),
    ('  * item|', 'raw', '  * item\n|'),
    ('* H\n  a\n  b|   ', 'ret', '* H\n  a\n  b\n  |'),
    ('* H\n  a\n  b|   ', 'raw', '* H\n  a\n  b\n|   '),
    ('  # text|', 'ret', '  # text\n  |'),
    ('  # text|', 'raw', '  # text\n|'),
    ('|* H', 'ret', '\n|* H'),
    ('*| TODO H', 'ret', '* TODO H\n|'),
    ('* |TODO H', 'ret', '* TODO H\n|'),
    ('* TOD|O H', 'ret', '* TODO H\n|'),
    ('* TODO| H', 'ret', '* TODO H\n|'),
    ('* TODO |H', 'ret', '* TODO\n|H'),
    ('* TODO [#|A] H', 'ret', '* TODO [#A] H\n|'),
    ('* TODO [#A] |H', 'ret', '* TODO [#A]\n|H'),
    ('* |H', 'ret', '*\n|H'),
    ('* A| B', 'ret', '* A\n|B'),
    ('* H| :tag:', 'ret', '* H                 :tag:\n|'),
    ('* H |:tag:', 'ret', '* H :tag:\n|'),
    ('* H :t|ag:', 'ret', '* H :tag:\n|'),
    ('* H :tag:|', 'ret', '* H :tag:\n|'),
    ('* A|B :tag:', 'ret', '* A                 :tag:\n|B'),
    ('* A B| C   :tag:', 'ret', '* A B               :tag:\n|C'),
    ('* A  |  B', 'ret', '* A\n|B'),
    ('* TODO  |', 'ret', '* TODO\n|'),
    ('* H|   ', 'ret', '* H\n|'),
    ('* H|\n  next', 'ret', '* H\n|\n  next'),
    ('* H|\n  - one', 'ret', '* H\n|\n  - one'),
    ('\n|  text', 'ret', '\n\n|text'),
    ('one\n  |two', 'join', 'one| two'),
    ('a   \n   b|', 'join', 'a| b'),
    ('one(\n |two', 'join', 'one(|two'),
    ('abc\n|)', 'join', 'abc|)'),
    ('hello\n|, world', 'join', 'hello| , world'),
    ('你好\n|世界', 'join', '你好| 世界'),
    ('abc\n|\nend', 'join', 'abc|\nend'),
    ('* H\n|body', 'join', '* H| body'),
    ('* TODO H   :a:b:\n| next\n', 'join', '* TODO H| next       :a:b:\n'),
    ('* H\n|* H2\n', 'join', '* H| * H2\n'),
    ('abc|\nxyz\n', 'join', '|abc\nxyz\n'),
    ('* H| :tag:\n  body', 'next', '* H| body            :tag:'),
    ('* H|', 'adapt', '* H\n  |'),
    ('* Head|ing  :tag:', 'keep', '* Head     :tag:\n|ing'),
]

with TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    path = root / "headings.org"
    options = ("(import (cf extensions)) (set-default! 'org-tags-column -25) "
               "(set-default! 'org-startup-folded 'showeverything) ")
    if "ORG_SOURCE" in os.environ:
        refs = reference_edits(root, [forms(*row[:2]) for row in fixtures])
        for row, expected in zip(fixtures, refs):
            assert expected == row[-1], (row, expected)
    errors = []
    for source, kind, expected in fixtures:
        left, _, right = source.partition("|")
        extra = {"adapt": "(set-default! 'org-startup-indented #f) (set-default! 'org-adapt-indentation #t)",
                 "keep": "(set-default! 'org-auto-align-tags #f)"}.get(kind, "")
        with editor(path, left + right, options + extra) as (send, check):
            command = {"raw": b"\n", "join": b"\x1b^", "next": b"\x15\x1b^"}.get(kind, b"\r")
            try:
                check(b"\x06" * len(left) + command + b"\x11!", expected.replace("|", "!", 1))
            except AssertionError as e:
                errors.append((source, kind, e.args[0][1:]))
    assert not errors, errors
    print("Headline split, joins, list and source indentation matched", len(fixtures))

    doc = "[[*Goal]]\r\n* Goal\r\n"
    with editor(path, doc, options + "(set-default! 'org-return-follows-link #t)") as (send, check):
        check(b"\x06\r!", "[[*Goal]]\r\n!* Goal\r\n")
        check(undo, doc)
    with editor(path, "* A B :tag:\r\n", options) as (send, check):
        check(b"\x06" * 3 + b"\r", "* A                 :tag:\r\nB\r\n")
        check(undo, "* A B :tag:\r\n")
    print("Optional return on a link and CRLF headings passed")
