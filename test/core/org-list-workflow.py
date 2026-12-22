# SPDX-License-Identifier: GPL-3.0-or-later
"""Compare complete list edits including point with GNU Org 9.8.13."""
import os
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, undo
from org_upstream import mx, reference_edits

cases = []


def example(command, source, expected, keys=None):
    cases.append((source, f"(org-{command})", expected, keys or mx("org-" + command)))


doc = "* Tasks [0/3]\n- [ ] One\n  detail\n  - a\n- [ ] |Two\n  more\n  + b\n  + c\n- [X] Three\n\nEnd\n"
plain = doc.replace("|", "")
for cmd, prefix in [("beginning-of-item", "- [ ] Two"), ("end-of-item", "- [X] Three"),
                    ("previous-item", "- [ ] One"), ("next-item", "- [X] Three"),
                    ("beginning-of-item-list", "- [ ] One"), ("end-of-item-list", "\nEnd")]:
    example(cmd, doc, plain.replace(prefix, "|" + prefix))
example("move-item-up", doc,
        "* Tasks [0/3]\n- [ ] |Two\n  more\n  + b\n  + c\n- [ ] One\n  detail\n  - a\n- [X] Three\n\nEnd\n")
example("move-item-down", doc,
        "* Tasks [0/3]\n- [ ] One\n  detail\n  - a\n- [X] Three\n- [ ] |Two\n  more\n  + b\n  + c\n\nEnd\n",
        b"\x1b[1;3B")
example("move-item-down", "- |A\n- B", "- B\n- |A")
example("indent-item", doc,
        "* Tasks [1/2]\n- [ ] One\n  detail\n  - a\n  - [ ] |Two\n    more\n  - b\n  - c\n- [X] Three\n\nEnd\n",
        b"\x1b[1;3C")
example("indent-item-tree", doc,
        "* Tasks [1/2]\n- [ ] One\n  detail\n  - a\n  - [ ] |Two\n    more\n    + b\n    + c\n- [X] Three\n\nEnd\n",
        b"\x1b[1;4C")
example("indent-item-tree", "- |One\n  - Child\n- Two\n", " - |One\n   - Child\n - Two\n")
example("outdent-item-tree", "- A\n  + |X\n    - X1\n  + Y\n- B\n", "- A\n- |X\n  - X1\n  - Y\n- B\n")
example("outdent-item", "- A\n  + x\n  + |y\n  + z\n- B\n", "- A\n  + x\n- |y\n  + z\n- B\n")
example("cycle-list-bullet", doc, doc.replace("- [", "+ ["), b"\x03-")
example("shiftleft", "- A\n- |B\n", "1) A\n2) |B\n", b"\x1b[1;2D")
example("shiftright", "- A\n- |B\n", "+ A\n+ |B\n", b"\x1b[1;2C")
example("cycle-list-bullet", "- A\n  + |B\n  + C\n", "- A\n  * |B\n  * C\n")
example("cycle-list-bullet", "3. A\n6. |B\n   - b\n9. C\n", "1) A\n2) |B\n   - b\n3) C\n")
example("list-repair", "1. [@6] x\n7. |y\n3. z\n", "6. [@6] x\n7. |y\n8. z\n")
example("list-repair", "- x\n+ |y\n1. z\n", "- x\n- |y\n- z\n")
example("list-repair", "- x\n   + A\n     - |B\n- y\n", "- x\n  + A\n    - |B\n- y\n")
example("list-repair", "- [X] |A\n  - [ ] B\n- C\n", "- [ ] |A\n  - [ ] B\n- C\n")
example("toggle-item nil", doc, doc.replace("- [ ] |Two", "[ ] |Two"), mx("org-toggle-item"))
example("ctrl-c-minus", "* Header\n|Text\n", "* Header\n|- Text\n", b"\x03-")
example("ctrl-c-star", "* Header\n- [ ] |Text\n", "* Header\n|** TODO Text\n", b"\x03*")
example("toggle-heading", "* Header\n** |TODO A :hey:\nbody\n", "* Header\n|TODO A :hey:\nbody\n")
example("list-make-subtree", doc,
        "* Tasks [0/3]\n** TODO One\ndetail\n*** a\n** TODO Two\nmore\n*** b\n*** c\n** DONE Three\n|\nEnd\n", b"\x03\x1b[42;5u")
example("list-make-subtree", "- |Title :: description\n  body\n- [X] Next\n", "*  Title description\nbody\n* DONE Next\n|")
example("toggle-radio-button", doc, doc.replace("0/3", "1/3").replace("[ ] |Two", "[X] |Two")
        .replace("[X] Three", "[ ] Three"), b"\x03\x18\x12")
example("toggle-radio-button", "- [X] A\n- [X] |B\n", "- [ ] A\n- [ ] |B\n")
example("reset-checkbox-state-subtree", doc, doc.replace("[X]", "[ ]"))
example("reset-checkbox-state-subtree", "* T\n- [ ] |A\n- [X] B\n** Child\n- [X] X\n",
        "* T\n- [ ] |A\n- [ ] B\n** Child\n- [ ] X\n")
example("toggle-checkbox", "* |T [0/2]\n- [ ] A\n- [ ] B\n", "* |T [2/2]\n- [X] A\n- [X] B\n")
example("toggle-checkbox", "#+ATTR_ORG: :radio t\n- [X] A\n- [ ] |B\n", "#+ATTR_ORG: :radio t\n- [ ] A\n- [X] |B\n")


example("insert-item", "- |Alpha\n- Beta\n", "- |\n- Alpha\n- Beta\n")
example("insert-item", "- A|lpha\n- Beta\n", "- A\n- |lpha\n- Beta\n")
example("insert-item", "- Alpha|\n  - child\n- Beta\n", "- Alpha\n- |\n  - child\n- Beta\n")
example("meta-return", "- [X] |Alpha\n- Beta\n", "- |\n- [X] Alpha\n- Beta\n", b"\x1b[13;3u")
example("meta-return", "- A\n  |more\n- B\n", "- A\n- |\n  more\n- B\n")
example("insert-item", "1. [@7] A|\n2. B\n3. C\n", "7. [@7] A\n8. |\n9. B\n10. C\n")
example("insert-item", "1. A\n   conti|nue\n   - sub\n2. B\n", "1. A\n   conti\n2. |nue\n   - sub\n3. B\n")
example("insert-item", "- |A :: description\n- B :: desc\n", "- | :: \n- A :: description\n- B :: desc\n")
example("insert-item t", "* T [1/2]\n- [X] A|\n- [ ] B\n", "* T [1/3]\n- [X] A\n- [ ] |\n- [ ] B\n",
        b"\x1b[13;4u")
example("insert-item", "1. A\n2. B|", "1. A\n2. B\n3. |")


def to_point(text):
    before = text.split("|")[0]
    return b"\x0e" * before.count("\n") + b"\x06" * len(before.split("\n")[-1])


with TemporaryDirectory() as temp:
    root = Path(temp).resolve()
    path = root / "list.org"
    if "ORG_SOURCE" in os.environ:
        verified = reference_edits(root, [(s, c) for s, c, _, _ in cases])
        for case, found in zip(cases, verified):
            assert found == case[2], (case[1], repr(found), repr(case[2]))
    for s, command, expected, keys in cases:
        with editor(path, s.replace("|", "")) as (send, check):
            try:
                check(to_point(s) + keys + b"!", expected.replace("|", "!"))
            except AssertionError as exc:
                raise AssertionError((command, s, exc)) from exc
    print(f"{len(cases)} Org list text and point checks passed")
    with editor(path, "1. A\r\n5. [@9] 中文\r\n7. Three\r\n   - Child\r\n") as (send, check):
        check(mx("org-list-repair"), "1. A\r\n9. [@9] 中文\r\n10. Three\r\n    - Child\r\n")
        check(undo, "1. A\r\n5. [@9] 中文\r\n7. Three\r\n   - Child\r\n")
    with editor(path, "- [X] A\n- [ ] B\n") as (send, check):
        send(mx("org-list-checkbox-radio-mode"), b"radio-mode on")
        check(b"\x0e\x03\x03", "- [ ] A\n- [X] B\n")
    with editor(path, "* T\n:PROPERTIES:\n:ORDERED: t\n:END:\n- [ ] A\n- [ ] B\n") as (send, check):
        send(b"\x0e" * 5 + b"\x03\x03", b"unchecked box at line 5")
    with editor(path, "* T\n- A\n  + X\n    - Y\n- B\n") as (send, check):
        send(b"\x0e\x0e" + mx("org-outdent-item"), b"Cannot outdent an item without its children")
        send(mx("org-indent-item"), b"Cannot indent the first item")
    with editor(path, "- A\n- B\n#+begin_example\n- X\n#+end_example\n") as (send, check):
        send(b"\x0e\x0e\x0e" + mx("org-cycle-list-bullet"), b"Not in an item")
    with editor(path, "- A\n  #+begin_src text\n  - X\n  #+end_src\n- B\n") as (send, check):
        send(b"\x0e\x0e" + mx("org-cycle-list-bullet"), b"Not in an item")
        check(b"\x1b<\x03-", "+ A\n  #+begin_src text\n  - X\n  #+end_src\n+ B\n")
    with editor(path, "1. A\n2. B\n3. C\n4. D\n") as (send, check):
        check(b"\x0e\x00\x0e\x0e" + mx("org-indent-item-tree") + b"!", "1. A\n   1. B\n   2. C\n2. !D\n")
    with editor(path, "* T [0/3]\n- [ ] A\n- [ ] B\n- [ ] C\n") as (send, check):
        check(b"\x0e\x0e\x00\x0e\x0e" + mx("org-toggle-checkbox"),
              "* T [2/3]\n- [ ] A\n- [X] B\n- [X] C\n")
    opts = """(import (cf extensions))
    (set-default! 'org-list-use-circular-motion #t)
    (set-default! 'org-list-allow-alphabetical #t)"""
    with editor(path, "a. One\nb. Two\nc. Three\n", opts) as (send, check):
        check(mx("org-move-item-up"), "a. Two\nb. Three\nc. One\n")
        check(mx("org-move-item-down"), "a. One\nb. Two\nc. Three\n")
        check(b"\x05" + mx("org-insert-item"), "a. One\nb. \nc. Two\nd. Three\n")
