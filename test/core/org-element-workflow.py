# SPDX-License-Identifier: GPL-3.0-or-later
"""Org-element motion, regions and editing, with an optional 9.8.13 oracle."""
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, undo
from org_upstream import mx, upstream, reference_edits

documents = ["""#+TITLE: Sample
* A
one
two

more here.

- first
  continuation
- second
  - sub
  - another

| A | B |
| 1 | 2 |

#+name: test
#+begin_src scheme
(+ 1 2)
#+end_src

** Child
text
* B
last
""", """* TODO A
SCHEDULED: <2024-02-01 Thu>
:PROPERTIES:
:ID: test
:K: v
:END:
:LOGBOOK:
one
:END:
body
#+begin_quote
a paragraph
#+end_quote
* B
""", """#+TITLE: Demo
* TODO One :work:
- alphabet
- beta
  - child
  - child two
- gamma

———

#+begin_example
(* a b)
#+end_example

* Two
** Second
last"""]
queries = ("forward", "backward", "up", "down", "mark", "element", "subtree", "block")
oracle = """(require 'json)
  (org-fold-show-all)
  (dolist (op '(org-forward-element org-backward-element org-up-element org-down-element
                org-mark-element org-narrow-to-element org-narrow-to-subtree org-narrow-to-block))
    (let ((out nil))
      (goto-char (point-min))
      (while (not (eobp))
        (push
          (save-excursion
            (save-restriction
              (setq mark-active nil)
              (condition-case nil
                  (progn (funcall op)
                    (cond ((eq op 'org-mark-element) (vector (1- (point)) (1- (mark))))
                          ((memq op '(org-narrow-to-element org-narrow-to-subtree org-narrow-to-block))
                           (vector (1- (point-min)) (1- (point-max))))
                          (t (1- (point)))))
                (error -1))))
          out)
        (forward-line 1))
      (princ (json-encode (nreverse out))) (terpri)))"""


def gnu(root, raw):
    return [json.loads(line) for line in upstream(root, raw, oracle).splitlines()]

# Scalar positions. A pair denotes the half-open region, -1 an error.
fixtures = [
    [
        [16, 180, 29, 29, 29, 41, 41, 94, 64, 94, 93, 93, 94, 115, 115, 115, 166, 166, 166, 166, 166, 180, 180, -1, 189],  # forward
        [-1, -1, 16, 20, 20, 20, 29, 29, 43, 41, 66, 73, 41, 41, 94, 94, 94, 115, 115, 115, 115, 16, 166, 16, 180],  # backward
        [-1, -1, 16, 16, 16, 16, 16, 16, 41, 41, 64, 73, 16, 16, 94, 16, 16, 16, 16, 16, 16, 16, 166, -1, 180],  # up
        [-1, 20, -1, -1, -1, -1, -1, 42, -1, 66, 74, 85, 42, 95, -1, 95, -1, -1, -1, -1, -1, 175, -1, 184, -1],  # down
        [[0, 16], [16, 180], [20, 29], [20, 29], [20, 29], [29, 41], [29, 41], [41, 94], [43, 64], [64, 93], [73, 93], [81, 93], [41, 94], [94, 115], [104, 114], [94, 115], [115, 166], [115, 166], [115, 166], [115, 166], [115, 166], [166, 180], [175, 180], [180, 189], [184, 189]],  # mark
        [[0, 16], [16, 180], [20, 29], [20, 29], [20, 29], [29, 41], [29, 41], [41, 93], [43, 64], [66, 93], [73, 93], [85, 93], [41, 93], [94, 114], [104, 114], [94, 114], [115, 166], [115, 166], [115, 166], [115, 166], [115, 166], [166, 180], [175, 180], [180, 189], [184, 189]],  # element
        [-1, [16, 179], [16, 179], [16, 179], [16, 179], [16, 179], [16, 179], [16, 179], [16, 179], [16, 179], [16, 179], [16, 179], [16, 179], [16, 179], [16, 179], [16, 179], [16, 179], [16, 179], [16, 179], [16, 179], [16, 179], [166, 179], [166, 179], [180, 189], [180, 189]],  # subtree
        [-1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, [115, 166], [115, 166], [115, 166], [115, 166], [115, 166], -1, -1, -1, -1],  # block
    ],
    [
        [135, 37, 72, 60, 72, 72, 92, 92, 92, 97, 135, 135, 135, -1],  # forward
        [-1, 0, 9, 37, 50, 37, 37, 72, 72, 72, 92, 97, 97, 0],  # backward
        [-1, 0, 0, 37, 37, 0, 0, 72, 0, 0, 0, 97, 0, -1],  # up
        [9, -1, 50, -1, -1, 50, 82, -1, 82, -1, 111, -1, 111, -1],  # down
        [[0, 135], [9, 37], [37, 72], [50, 60], [60, 66], [37, 72], [72, 92], [82, 86], [72, 92], [92, 97], [97, 135], [111, 123], [97, 135], [135, 139]],  # mark
        [[0, 135], [9, 37], [50, 66], [50, 60], [60, 66], [50, 66], [82, 86], [82, 86], [82, 86], [92, 97], [111, 123], [111, 123], [111, 123], [135, 139]],  # element
        [[0, 134], [0, 134], [0, 134], [0, 134], [0, 134], [0, 134], [0, 134], [0, 134], [0, 134], [0, 134], [0, 134], [0, 134], [0, 134], [135, 139]],  # subtree
        [-1, -1, -1, -1, -1, -1, -1, -1, -1, -1, [111, 123], -1, [111, 123], -1],  # block
    ],
    [
        [14, 127, 83, 74, 74, 74, 83, 83, 88, 88, 127, 127, 127, 127, -1, -1, 147],  # forward
        [-1, -1, 14, 32, 45, 50, 43, 32, 32, 83, 83, 88, 88, 88, 14, 127, 133],  # backward
        [-1, -1, 14, 32, 43, 50, 32, 14, 14, 14, 14, 14, 14, 14, -1, 127, 133],  # up
        [-1, 32, 33, 45, 51, 64, 76, 33, -1, -1, -1, -1, -1, -1, 133, 143, -1],  # down
        [[0, 14], [14, 127], [32, 83], [43, 74], [50, 74], [60, 74], [74, 82], [32, 83], [83, 88], [83, 88], [88, 127], [88, 127], [88, 127], [88, 127], [127, 147], [133, 147], [143, 147]],  # mark
        [[0, 14], [14, 127], [32, 82], [45, 74], [50, 74], [64, 74], [76, 82], [32, 82], [83, 88], [83, 88], [88, 127], [88, 127], [88, 127], [88, 127], [127, 147], [133, 147], [143, 147]],  # element
        [-1, [14, 126], [14, 126], [14, 126], [14, 126], [14, 126], [14, 126], [14, 126], [14, 126], [14, 126], [14, 126], [14, 126], [14, 126], [14, 126], [127, 147], [133, 147], [133, 147]],  # subtree
        [-1, -1, -1, -1, -1, -1, -1, -1, -1, -1, [88, 127], [88, 127], [88, 127], [88, 127], -1, -1, -1],  # block
    ],
]

audit = r"""(import (cf extensions) (cf org-outline) (cf org-element) (cf org-traverse))
(define-interactive (audit-elements ctx) "Check structural ranges"
  (let* ((s (ctx 'view 'visible)) (rows (org-scan s)) (size (string-length s))
         (idx (org-elements rows)) (failures '()))
    (for-each
      (lambda (op expected)
        (do ((i 0 (+ i 1)) (xs expected (cdr xs))) ((null? xs))
          (let* ((p (org-pos rows i))
                 (result (guard (e (else -1))
                           (case op
                             ((up down forward backward) (element-target idx size p op))
                             (else (call-with-values
                                     (lambda () (element-bounds rows (element-at idx p) op)) list))))))
            (unless (equal? result (car xs))
              (set! failures (cons (list op (+ 1 i) result (car xs)) failures))))))
      '(forward backward up down mark element subtree block) 'EXPECTED)
    (if (null? failures) "All elements matched" (format "Different ~a" (reverse failures)))))"""


def literal(obj):
    if isinstance(obj, int):
        return str(obj)
    return "(" + " ".join(literal(child) for child in obj) + ")"


with TemporaryDirectory() as tmp:
    root = Path(tmp)
    path = root / "structure.org"
    total = 0
    for raw, expected in zip(documents, fixtures, strict=True):
        assert all(len(row) == len(raw.splitlines()) for row in expected)
        if "ORG_SOURCE" in os.environ:
            assert gnu(root, raw) == expected
        with editor(path, raw, audit.replace("EXPECTED", literal(expected)), size=(20, 240)) as (send, check):
            send(mx("audit-elements"), b"All elements matched", 1)
            check(b"", raw)
        total += sum(map(len, expected))
    print(total, "element motions and ranges matched the Org 9.8.13 fixtures")

    cases = [
        ("* A\none\n\n|second\n\nthird\n", "org-drag-element-backward", "* A\n|second\n\none\n\nthird\n"),
        ("* A\none\n\nsec|ond\n\nthird\n", "org-drag-element-forward", "* A\none\n\nthird\n\nsec|ond\n"),
        ("* A\none\n\nsec|ond\n\nthird\n", "org-transpose-element", "* A\nsecond\n\none\n\n|third\n"),
        ("* A\none\n\n|second\n\n\nthird", "org-drag-element-forward", "* A\none\n\nthird\n\n\n|second"),
        ("* A\none\n\n|second\n\n\nthird", "org-transpose-element", "* A\nsecond\n\none\n\n\n|third"),
        ("* A\n|line1\nline2", "org-drag-line-forward", "* A\nline2\n|line1\n"),
        ("* A\nline1\nli|ne2\n", "org-drag-line-backward", "* A\nli|ne2\nline1\n"),
    ]
    if "ORG_SOURCE" in os.environ:
        edits = [(raw, f"({op}{' 1' if 'line' in op else ''})") for raw, op, _ in cases]
        assert reference_edits(root, edits) == [expected for _, _, expected in cases]
    for raw, op, expected in cases:
        with editor(path, raw.replace("|", "")) as (send, check):
            keys = b"\x06"*raw.index("|") + mx(op)
            check(keys + b"X", expected.replace("|", "X"))
            check(undo + undo, raw.replace("|", ""))
    for eol in ("\n", "\r\n"):
        text = ("* A\ntext\n\n** B\nbody\n* C\n").replace("\n", eol)
        with editor(path, text) as (send, check):
            check(b"\x0e\x18ns\x1b>X\x18nw", text.replace("body", "bodyX"))
            check(undo, text)
        with editor(path, text) as (send, check):
            check(b"\x0e\x18ne\x1b>X\x18nw", text.replace("** B", "X** B"))
        with editor(path, text) as (send, check):
            check(b"\x0e\x1bhX", text.replace("text"+eol+eol, "X"))
        with editor(path, text) as (send, check):
            check(b"\x1b}X", text.replace("* C", "X* C"))
        with editor(path, text) as (send, check):
            check(b"\x03%P\x1b>\x03&Q", "QP"+text)
        with editor(path, text) as (send, check):
            send(b"\x03\x0a", b"Go to heading")
            check(b"B\rX", text.replace("** B", "X** B"))
    raw = "* Root\n#+name: test\n#+begin_src scheme\n(+ 1 2)\n#+end_src\n\n** End\n"
    with editor(path, raw) as (send, check):
        check(b"\x03\x1bf\x18nb\x1b<X\x18nw", raw.replace("#+name:", "X#+name:"))
    with editor(path, raw) as (send, check):
        toggle = mx("org-toggle-narrow-to-subtree")
        check(toggle+toggle+b"\x1b>Z", raw+"Z")
    raw = "* A\n[[*Destination]]\n* Destination\n"
    with editor(path, raw) as (send, check):
        send(b"\x0e\x03\x0f", b"Org heading")
        check(b"\x03&X", raw.replace("[[", "X[["))
    print("Line and element swaps, narrowing, heading jumps and tracked marks passed")

    positions = [
        ([2, 3, 5, 5, 7, 7, 10, 10, 10, 11, 12, 13, 16, 16, 16, 19, 19, 19, 20, 21, 23, 23, 24, 25, 26],
         [1, 1, 2, 3, 3, 5, 5, 7, 7, 7, 10, 11, 12, 13, 13, 13, 16, 16, 16, 19, 20, 21, 21, 23, 24]),
        ([2, 3, 7, 7, 7, 7, 8, 9, 10, 11, 12, 13, 14, 15], [1, 1, 2, 3, 3, 3, 3, 7, 8, 9, 10, 11, 12, 13]),
        ([2, 3, 8, 8, 8, 8, 8, 10, 10, 12, 12, 13, 14, 16, 16, 17, 17], [1, 1, 2, 3, 3, 3, 3, 3, 8, 8, 10, 10, 12, 13, 14, 14, 16]),
    ]
    extra = """(import (cf extensions))
    (define-interactive (where-line ctx) "Logical line"
      (let-values (((p m) (ctx 'selection))) (format "Row ~a!" (+ 1 (vector-ref (ctx 'view 'line-at p) 0)))))"""
    for raw, results in zip(documents, positions):
        if "ORG_SOURCE" in os.environ:
            lines = upstream(root, raw, """(org-fold-show-all)
              (dolist (op '(org-forward-paragraph org-backward-paragraph))
                (goto-char 1) (while (not (eobp))
                  (save-excursion (funcall op) (princ (format "%d " (line-number-at-pos)))) (forward-line))
                (terpri))""")
            assert [list(map(int, row.split())) for row in lines.splitlines()] == list(results)
        with editor(path, raw, extra) as (send, check):
            for op, points in zip(("forward", "backward"), results):
                for i, target in enumerate(points):
                    keys = b"\x1b<"+b"\x0e"*i + mx("org-"+op+"-paragraph")
                    send(keys+mx("where-line"), f"Row {target}!".encode(), 2)
    special = """(import (cf extensions)) (set-default! 'org-special-ctrl-a/e #t)
      (set-default! 'org-ctrl-k-protect-subtree 'error)
      (set-default! 'org-special-ctrl-k #t) (set-default! 'fill-column 16)"""
    for raw, keys, expected in [
        ("* TODO [#A] Hello :tag:\n", b"\x01\x11X", "* TODO [#A] XHello :tag:\n"),
        ("* TODO [#A] Hello :tag:\n", b"\x05\x11X", "* TODO [#A] HelloX :tag:\n"),
        ("- [ ] Hello\n", b"\x01X", "- [ ] XHello\n"),
        ("* Head :tag:\nbody\n* B\n", b"\x0b", "\nbody\n* B\n"),
        ("* Head :tag:\nbody\n* B\n", b"\x05\x0b", "* Head\nbody\n* B\n"),
        ("* H\none two three four five six seven eight\n\nnext\n", b"\x0e\x1bq",
         "* H\none two three\nfour five six\nseven eight\n\nnext\n"),
        ("* H\n- [ ] one two three four five six seven eight\n- child\n", b"\x0e\x1bq",
         "* H\n- [ ] one two\n  three four\n  five six seven\n  eight\n- child\n"),
        ("* H\none [[file:a b][long words]] next\n* B\n", b"\x0e\x1bq",
         "* H\none\n[[file:a b][long words]]\nnext\n* B\n"),
        ("A 12/3,", b"\x06"*3 + mx("org-increase-number-at-point"), "A 5,"),
        ("N 012.5\n", b"\x06"*3 + b"\x1b2"+mx("org-increase-number-at-point"), "N 14.5\n"),
        ("| 9 | 5 |\n| 1 | 8 |\n", b"\x06"*2+mx("org-increase-number-at-point"), "| 10 | 5 |\n|  1 | 8 |\n"),
    ]:
        with editor(path, raw, special) as (send, check):
            check(keys, expected)
            check(undo, raw)
    raw = "* Head\nbody\n* B\n"
    with editor(path, raw, special) as (send, check):
        send(b"\t\x0b", b"Hidden subtree protected")
        check(b"", raw)
    print("112 paragraph movements, protected kills, context-sensitive editing, filling and arithmetic passed")
