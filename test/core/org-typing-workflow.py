# SPDX-License-Identifier: GPL-3.0-or-later
"""Self-insertion, transposition and field edits in Org mode."""
from pathlib import Path
from tempfile import TemporaryDirectory
import os
from editor_pty import editor, undo
from org_upstream import reference_edits, mx


def forms(s, start, kind):
    action = {"delete": "(org-delete-char 1)", "back": "(org-delete-backward-char 1)",
              "insert": "(org-self-insert-command 1)", "transpose": "(org-transpose-words)",
              "tab": "(org-cycle) (let ((last-command 'org-cycle)) (org-self-insert-command 1))",
              "return": "(org-return) (let ((last-command 'org-return)) (org-self-insert-command 1))"}[kind]
    return "|" + s, f"""(let ((org-tags-column -25) (last-command-event ?X))
      (forward-char {start}) {action} (insert "!") (goto-char (point-min)))"""


# Full documents after inserting a literal ! as a caret probe.
fixtures = [
    ('| abc | def |\n', 1, 'delete', '||!abc  | def |\n'),
    ('| abc | def |\n', 1, 'back', '|! abc | def |\n'),
    ('| abc | def |\n', 2, 'delete', '|| !bc  | def |\n'),
    ('| abc | def |\n', 2, 'back', '||!abc  | def |\n'),
    ('| abc | def |\n', 3, 'delete', '|| a!c  | def |\n'),
    ('| abc | def |\n', 3, 'back', '|| !bc  | def |\n'),
    ('| abc | def |\n', 4, 'delete', '|| ab!  | def |\n'),
    ('| abc | def |\n', 4, 'back', '|| a!c  | def |\n'),
    ('| abc | def |\n', 5, 'delete', '|| abc! | def |\n'),
    ('| abc | def |\n', 5, 'back', '|| ab!  | def |\n'),
    ('| abc | def |\n', 6, 'delete', '|| abc ! def |\n'),
    ('| abc | def |\n', 6, 'back', '|| abc! | def |\n'),
    ('| ab   | b |\n', 2, 'insert', '|| X!ab  | b |\n'),
    ('| ab   | b |\n', 3, 'insert', '|| aX!b  | b |\n'),
    ('| ab   | b |\n', 4, 'insert', '|| abX!  | b |\n'),
    ('| ab   | b |\n', 5, 'insert', '|| ab X! | b |\n'),
    ('| ab   | b |\n', 6, 'insert', '|| ab  X! | b |\n'),
    ('| a | b |\n| c | d |\n', 2, 'tab', '|| a | X! |\n| c | d |\n'),
    ('| a | b |\n| c | d |\n', 2, 'return', '|| a | b |\n| X! | d |\n'),
    ('| one | two |\n| xxx | yyy |\n', 2, 'tab', '|| one | X!   |\n| xxx | yyy |\n'),
    ('| one | two |\n| xxx | yyy |\n', 2, 'return', '|| one | two |\n| X!   | yyy |\n'),
    ('| a |   3 |\n| b | 222 |\n', 2, 'tab', '|| a | X!   |\n| b | 222 |\n'),
    ('| a |   3 |\n| b | 222 |\n', 2, 'return', '|| a |   3 |\n| X! | 222 |\n'),
    ('* Heading    :work:\n', 4, 'insert', '|* HeX!ading         :work:\n'),
    ('* Heading    :work:\n', 4, 'delete', '|* He!ding           :work:\n'),
    ('* Heading    :work:\n', 4, 'back', '|* H!ading           :work:\n'),
    ('one two', 4, 'transpose', '|two one!'),
    ('*one* /two/', 6, 'transpose', '|/two/ *one*!'),
    ('* A B', 4, 'transpose', '|* B A!'),
    ('* A B', 2, 'transpose', '|A *! B'),
    ('one two', 3, 'transpose', '|two one!'),
    ('foo ~bar~!', 4, 'transpose', '|~bar~ foo!!'),
    ('one-two more', 4, 'transpose', '|two-one! more'),
    ('甲 乙', 2, 'transpose', '|乙 甲!'),
    ('*bold name* text', 12, 'transpose', '|*bold text name*!'),
    ('a b_c y', 2, 'transpose', '|b_c a! y'),
    ('* TODO title', 7, 'transpose', '|* title TODO!'),
    ('hello [fn:2]', 6, 'transpose', '|fn [hello!:2]'),
]

with TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    path = root / "typing.org"
    init = "(import (cf extensions)) (set-default! 'org-tags-column -25)"
    if "ORG_SOURCE" in os.environ:
        refs = reference_edits(root, [forms(*row[:3]) for row in fixtures])
        for item, expected in zip(fixtures, refs):
            assert item[-1] == expected, (item, expected)
    errors = []
    for raw, start, kind, expect in fixtures:
        keys = {"insert": b"X", "delete": b"\x04", "back": b"\x7f", "transpose": b"\x1bt",
                "tab": b"\tX", "return": b"\rX"}[kind]
        with editor(path, raw, init) as (send, check):
            try:
                check(b"\x06" * start + keys + b"\x11!", expect[1:])
            except AssertionError as err:
                errors.append((kind, start, err.args[0][1:]))
    assert not errors, errors
    print("Typed text, field blanks, deletion, tags and Org emphasis matched", len(fixtures))

    raw = "| a | old |\n"
    with editor(path, raw, init) as (send, check):
        check(b"\x06\x06\tNew", "| a | New |\n")
        check(undo, raw)
        check(b"\x1b<\x06\x06\t\x06\x02X", "| a | Xold |\n")
        check(undo, raw)
        check(b"\x1b<\x06\x06\t\x07X", "| a | Xold |\n")
        check(undo, raw)
        check(b"\x1b<\x06\x06\t\x1b[200~Z\x1b[201~", "| a | Zold |\n")
        check(undo, raw)
    with editor(path, raw, init + " (set-default! 'org-table-auto-blank-field #f)") as (send, check):
        check(b"\x06\x06\tX", "| a | Xold |\n")
        check(undo, raw)
    for body, offset, key, expected in [
        ("| 中文 | x |\n", 2, b"\x04", "| 文   | x |\n"),
        ("| 甲    | x |\n", 2, "乙".encode(), "| 乙甲  | x |\n"),
        ("| e\u0301 | x |\n", 2, b"\x04", "|   | x |\n"),
        ("| 😀 | x |\r\n", 3, b"\x7f", "|    | x |\r\n"),
        ("| a   | x |\n", 2, mx("org-force-self-insert") + b"Z", "| Za   | x |\n"),
        ("| a   | x |\n", 2, mx("org-self-insert-command") + b"Z", "| Za  | x |\n"),
        ("#+begin_src text\n| a   |\n#+end_src\n", 19, b"X", "#+begin_src text\n| Xa   |\n#+end_src\n"),
    ]:
        with editor(path, body, init) as (send, check):
            check(b"\x06" * offset + key, expected)
            check(undo, body)
    print("Navigation cancellation, opt-out, literal input, CJK, graphemes, emoji and CRLF passed")
