# SPDX-License-Identifier: GPL-3.0-or-later
"""Check saved bytes, selection, undo and Save All with whitespace commands."""
from pathlib import Path
import re
from tempfile import TemporaryDirectory

from editor_pty import editor, redo, save, undo


def mx(name):
    return b"\x1bx" + name.encode() + b"\r"


trim = mx("delete-trailing-whitespace")
cleanup = mx("whitespace-cleanup")
on_save = mx("delete-trailing-whitespace-mode")
all_files = mx("save-all-buffers")
switch, mark, end = b"\x18\x1b[C", b"\x00", b"\x1b>"
with TemporaryDirectory() as tmp:
    root = Path(tmp)
    path = root / "demo.txt"
    # Check the painted runs, not just the command's echo area. Point
    # suppresses a warning at EOL, including before the CR in CRLF.
    source = "first  \r\nsecond\t \r\nlast\n"
    warn = rb"\x1b\[48;5;\d+m"
    with editor(path, source) as (send, check):
        shown = send(mx("toggle-trailing-whitespace"), b"Showing trailing whitespace")
        assert re.search(b"first" + warn + b"  ", shown), shown[-500:]
        assert re.search(b"second" + warn + b"   ", shown)
        end_line = send(b"\x05", b"1:8")
        assert b"first  " in end_line and not re.search(b"first" + warn, end_line)
        previous = send(b"\x02", b"1:7")
        assert re.search(b"first" + warn, previous)
        send(mx("toggle-trailing-whitespace"), b"Hiding trailing whitespace")
        check(b"", source)

    profile = """(import (cf extensions))
        (set-default! 'syntax-highlighting #f)
        (mode-default! 'text 'whitespace-style '(face lines-tail))
        (mode-default! 'text 'whitespace-line-column #f)
        (mode-default! 'text 'fill-column 5)"""
    source = "甲e\u0301👩‍💻XX\r\nx\tz\r\n"
    with editor(path, source, profile) as (send, check):
        active = send(mx("global-whitespace-mode"), b"Global Whitespace mode on")
        assert re.search("👩‍💻".encode() + warn + b"XX", active)
        assert re.search(b"x" + warn + b"       z", active)
        send(mx("whitespace-toggle-options"), b"Whitespace option")
        tabs = send(b"tabs\r", b"Whitespace tabs on")
        assert re.search(b"x" + warn + b"       " + rb"\x1b\[0m" + warn + b"z", tabs)
        send(b"\x150" + mx("whitespace-mode"), b"Whitespace mode off")
        send(mx("global-whitespace-mode"), b"Global Whitespace mode off")
        send(mx("global-whitespace-mode"), b"Global Whitespace mode on")
        local = send(mx("whitespace-mode"), b"Whitespace mode on")
        assert re.search(warn + b"XX", local)
        check(b"", source)

    profile = """(import (cf extensions))
        (mode-default! 'text 'whitespace-style '(space-mark tab-mark newline-mark))"""
    source = "a b\u00a0c\tZ\r\n\nlast"
    with editor(path, source, profile) as (send, check):
        visible = send(mx("whitespace-mode"), b"Whitespace mode on")
        plain = re.sub(rb"\x1b\[[0-9;?]*[a-zA-Z]", b"", visible).decode()
        assert "a·b°c→  Z↵" in plain and plain.count("↵") == 2, repr(plain)
        off = send(mx("whitespace-mode"), b"Whitespace mode off")
        assert "↵".encode() not in off
        lines = send(mx("whitespace-newline-mode"), b"Whitespace Newline mode on")
        assert lines.count("↵".encode()) == 2 and "→".encode() not in lines
        check(b"\x05!", source.replace("Z", "Z!"))
        check(undo, source)

    def strip_ansi(data):
        return re.sub(rb"\x1b\[[0-9;?]*[a-zA-Z]", b"", data).decode()

    bars = mx("indent-bars-mode")
    profile = """(import (cf extensions))
        (mode-default! 'text 'indent-bars-spacing 3)
        (mode-default! 'text 'whitespace-style '(space-mark tab-mark newline-mark))"""
    source = "   one  two\r\n\t汉字\n  \t    tail\n  partial\nword\tplain"
    with editor(path, source, profile) as (send, check):
        shown = strip_ansi(send(bars, b"Indent Bars mode on"))
        assert "│  one  two" in shown and "│  │    汉字" in shown, repr(shown)
        assert "│  │  │  │  tail" in shown, repr(shown)
        assert "│ partial" not in shown and "word│" not in shown, repr(shown)
        marks = strip_ansi(send(mx("whitespace-mode"), b"Whitespace mode on"))
        assert "│··one··two↵" in marks and "→  │    汉字↵" in marks, repr(marks)
        assert "··partial↵" in marks and "word→   plain" in marks, repr(marks)
        check(b"\x0e\x01\x06!", source.replace("汉字", "!汉字"))
        check(undo, source)
        assert "│" not in strip_ansi(send(bars, b"Indent Bars mode off"))
        check(b"", source)

    # The default spacing follows the buffer's effective indentation.
    profile = """(import (cf extensions))
        (mode-default! 'cpp 'c-basic-offset 2)"""
    with editor(root / "bars.cpp", "    int x;\n", profile) as (send, check):
        shown = strip_ansi(send(bars, b"Indent Bars mode on"))
        assert "│ │ int x;" in shown, repr(shown)
        check(b"", "    int x;\n")
    print("Indent bars follow effective indentation, mixed tabs and spaces without modifying text")

    source = "汉字\tx\r\ne\u0301\ty\n👩‍💻\tz\n\t\tA"
    expanded = "汉字    x\r\ne\u0301       y\n👩‍💻      z\n                A"
    with editor(path, source) as (_, check):
        check(mx("untabify"), expanded)
        check(mx("tabify"), source)
        check(undo, expanded)
        check(undo, source)
    with editor(path, "汉字\tA\tB\r\n\tC") as (_, check):
        check(b"\x06\x06" + mark + b"\x06" + mx("untabify"), "汉字    A\tB\r\n\tC")
        check(b"!", "汉字!A\tB\r\n\tC")
    with editor(path, "x       a        b\r\n") as (_, check):
        check(b"\x06" + mark + b"\x157\x06" + mx("tabify"), "x\ta        b\r\n")
        check(b"!", "x!a        b\r\n")

    source = "one \t \r\ntwo \t\nthree  \r\n \r\n\t"
    clean = "one\r\ntwo\nthree\r\n"
    with editor(path, source) as (_, check):
        check(trim, clean)
        check(undo, source)
        check(redo, clean)
    with editor(path, source) as (_, check):
        check(b"\x0e" + mark + b"\x0e" + trim, "one \t \r\ntwo\nthree  \r\n \r\n\t")
    with editor(path, source) as (_, check):
        check(b"\x18h" + trim, clean + "\r\n")
    with editor(path, source, "(import (cf runtime)) (set-default! 'delete-trailing-lines #f)") as (_, check):
        check(trim, clean + "\r\n")
    with editor(path, "x  y  \n \t\nz") as (_, check):
        check(mark + b"\x06\x06" + trim, "x  y  \n \t\nz")
    with editor(path, "   \t\n \r\n  ") as (_, check):
        check(trim, "")
    with editor(root / "demo.md", "line   \r\nnext \t  \nend ") as (_, check):
        check(cleanup, "line  \r\nnext  \nend")
    with editor(root / "Makefile", "all:  \n\techo hello \n") as (_, check):
        check(cleanup, "all:\n\techo hello\n")
    with editor(path, "\tA\tB  \r\n") as (_, check):
        check(cleanup, "        A\tB\r\n")
        check(mx("indent-tabs-mode") + cleanup, "\tA\tB\r\n")

    # Save should relocate both ends across several separate edits.
    with editor(path, source) as (_, check):
        check(on_save + b"\x0e" + mark + b"\x06\x06", clean)
        check(b"!", "one\r\n!o\nthree\r\n")
    with editor(path, source) as (_, check):
        check(on_save, clean)
        check(on_save + undo, source)
        check(redo, clean)
    with editor(path, "X  \n" * 1600) as (_, check):
        check(on_save + end + b"!", "X\n" * 1600 + "!")
        check(on_save + undo, "X  \n" * 1600 + "!")

    # A rejecting hook must see the proposed text before any mutation.
    hook = r"""
(file-hook! 'before-save
  (lambda (path s) (when (equal? s "a\nb\n") (error 'test "Reject clean text"))))
"""
    with editor(path, "a  \nb \n", hook) as (send, check):
        send(on_save + save, b"Reject clean text")
        check(on_save + b"!", "!a  \nb \n")
    with editor(path, "a  \nb \n") as (send, check):
        path.write_text("external\n")
        send(on_save + save, b"File changed on disk")
        assert path.read_text() == "external\n"
        path.write_text("a  \nb \n")
        check(on_save + b"!", "!a  \nb \n")

    other = root / "other.txt"
    other.write_bytes(b"two \n\n")
    with editor(path, "one \r\n ", companions=[other]) as (send, check):
        send(on_save + b"X" + switch + on_save + b"Y" + all_files, b"Saved 2 buffers")
        assert path.read_bytes() == b"Xone\r\n" and other.read_bytes() == b"Ytwo\n"
        send(undo + on_save + switch + on_save + all_files, b"Saved 2 buffers")
        assert path.read_bytes() == b"Xone \r\n " and other.read_bytes() == b"Ytwo \n\n"
