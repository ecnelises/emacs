# SPDX-License-Identifier: GPL-3.0-or-later
"""Marker boundaries, diff3 choices, refinement, and checked source edits."""
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, undo


def mx(cmd):
    return b"\x1bx" + cmd.encode() + b"\r"


mode = mx("smerge-mode")
prefix = b"\x03^"
conflict = "<<<<<<< A\nA\n||||||| O\nO\n=======\nB\n>>>>>>> B\n"
second = "<<<<<<< A\nAA\n||||||| O\nOO\n=======\nBB\n>>>>>>> B\n"
with TemporaryDirectory() as tmp:
    path = Path(tmp) / "file.txt"
    content = "Intro\n" + conflict + "x\n" + second + "End\n"
    with editor(path, content) as (send, check):
        send(mode, b"smerge-mode on")
        send(prefix + b"n", b"Conflict")
        send(prefix + b"R", b"refined differences")
        for key, value in [(b"u", "A\n"), (b"b", "O\n"), (b"l", "B\n"), (b"a", "A\nO\nB\n")]:
            check(b"\x1b<" + prefix + b"n" + prefix + key, content.replace(conflict, value))
            check(undo, content)
        check(b"\x1b<" + prefix + b"n" + b"\x0e" * 5 + prefix + b"\r", content.replace(conflict, "B\n"))
        check(undo, content)
        check(b"\x1b>" + prefix + b"p" + prefix + b"u", content.replace(second, "AA\n"))
        check(undo, content)
        check(b"\x1b<" + prefix + b"n" + prefix + b"C",
              "Intro\n<<<<<<< A\nA\nx\nAA\n||||||| O\nO\nx\nOO\n=======\nB\nx\nBB\n>>>>>>> B\nEnd\n")
        check(undo, content)
        send(b"\x1b<" + prefix + b"n" + prefix + b"r", b"Overlapping changes")
        send(prefix + b"E", b"Conflict comparison")
        check(b"b", content.replace(conflict, "B\n"))
        check(undo, content)
    with editor(path, conflict.replace("\n", "\r\n")) as (send, check):
        check(mx("smerge-keep-lower"), "B\r\n")
    with editor(path, "<<<<<<<< a\nupper\n========\nlower\n>>>>>>>> b") as (send, check):
        send(mx("smerge-keep-base"), b"has no base")
        check(mx("smerge-keep-lower"), "lower\n")
    bad = conflict + "<<<<<<< a\nsecond\n"
    with editor(path, bad) as (send, check):
        send(mx("smerge-keep-upper"), b"Malformed")
        check(b"", bad)
    with editor(path, "<<<<<<< a\nA\nb\n||||||| base\na\nb\n=======\na\nB\n>>>>>>> b\n") as (send, check):
        check(mx("smerge-resolve"), "A\nB\n")
    print("Smerge navigation, sides, combine, review, diff3 resolution, CRLF and malformed boundaries passed")
