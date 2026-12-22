# SPDX-License-Identifier: GPL-3.0-or-later
"""Drive C-c ^ through the editor with a real minibuffer and undo stack."""
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, undo, cancel

sort, top, bottom = b"\x03^", b"\x1b<", b"\x1b>"
down, forward = b"\x0e", b"\x06"

with TemporaryDirectory() as tmp:
    path = Path(tmp) / "tasks.org"
    base = "* Parent\r\nintro\r\n"
    a = ("** TODO [#B] Alpha\r\nSCHEDULED: <2026-04-03 Fri>\r\n"
         ":PROPERTIES:\r\n:OWNER: zoe\r\n:END:\r\n*** Deep\r\ntext\r\n")
    b = ("** DONE [#A] Beta\r\nSCHEDULED: <2026-03-03 Tue>\r\n"
         ":PROPERTIES:\r\n:OWNER: ann\r\n:END:\r\n")
    c = "** TODO [#B] Gamma\r\n"
    tail = "* Outside"
    original = base + b + c + a + tail
    with editor(path, original) as (send, check):
        check(sort + b"a", base + a + b + c + tail)
        check(undo, original)
        check(top + sort + b"A", base + c + b + a + tail)
        check(top + sort + b"p", original)
        check(top + sort + b"o", base + c + a + b + tail)
        check(top + sort + b"s", base + b + a + c + tail)
        check(top + sort + b"S", base + a + b + c + tail)
        check(top + sort + b"rowner\r", base + b + a + c + tail)
        send(top + sort + cancel, b"Cancelled")
    with editor(path, "* Parent\n** 12 last\n** 2 two\n** 2 middle") as (send, check):
        check(sort + b"n", "* Parent\n** 2 two\n** 2 middle\n** 12 last")
    with editor(path, "* A\n* C\n** Child\n* B\n") as (send, check):
        check(down + b"\x00" + bottom + sort + b"a", "* A\n* B\n* C\n** Child\n")
    with editor(path, "- [ ] Z\n  nested\n  - child\n- [X] a\noutside\n- [ ] B") as (send, check):
        check(sort + b"a", "- [X] a\n- [ ] Z\n  nested\n  - child\noutside\n- [ ] B")
    ordered = "3) Z\r\n   1. subitem\r\n4) A"
    with editor(path, ordered) as (send, check):
        check(sort + b"a", "3) A\r\n4) Z\r\n   1. subitem")
        check(undo, ordered)
    table = "| Key | Value |\n|-----+-------|\n| x | 20 |\n| y | 4 |\n|---+---|\n| a | 0 |"
    with editor(path, table) as (send, check):
        check(down * 2 + forward * 6 + sort + b"n",
              table.replace("| x | 20 |\n| y | 4 |", "| y | 4 |\n| x | 20 |"))
        check(undo, table)
    print("Org subtree, region, metadata, number, table and list sort passed")
