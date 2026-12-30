# SPDX-License-Identifier: GPL-3.0-or-later
"""Work through the built-in editor tutorial with real keys in a PTY."""
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, undo

start, submit, reset, quit_lesson = b"\x08t", b"\x03\x03", b"\x03\x12", b"\x03\x0b"
previous, skip = b"\x03\x10", b"\x03\x0e"

with TemporaryDirectory() as tmp:
    path = Path(tmp) / "trip.txt"
    with editor(path, "original", size=(32, 96)) as (send, check):
        send(b"!" + start, b"Try C-n C-e")
        send(submit, b"Stop just after Station")
        send(b"\x0e\x05" + submit, b"2/9")
        send(b"oops" + submit, b"Change only the last digit")
        send(reset, b"Train 08:10")
        send(b"\x05\x7f5" + submit, b"3/9")
        send(b"\x0b" + undo + b"\x05!" + submit, b"4/9")
        send(b"\x0b\x0e\x01\x19" + submit, b"5/9")
        send(b"\x00\x1bf\x1bw\x05\x19" + submit, b"6/9")
        send(b"\x13Pier\x13\r" + submit, b"7/9")
        send(b"\x1bxupcase-word\r" + submit, b"8/9")
        send(b"\x182\x18o\x05!\x180" + submit, b"9/9")
        send(previous, b"8/9")
        send(skip, b"9/9")
        send(submit, b"Tutorial closed")
        assert path.read_text() == "original"
        check(undo, "original")

    with editor(path, "trip", size=(20, 76)) as (send, check):
        send(b"\x1bxhelp-with-tutorial\r", b"Try C-n C-e")
        send(skip + b"\x05!", b"Train 08:10!")
        send(b"\x15" + start, "Rev Emacs 入门".encode())
        send(quit_lesson, "已退出教程".encode())
        send(b"\x18btrip.txt\r", b"trip.txt")
        screen = send(start, b"Tutorial resumed")
        assert b"Train 08:10!" in screen, screen
        send(quit_lesson, b"Tutorial closed")
        send(b"\x1bOPt", b"Try C-n C-e")
        send(quit_lesson, b"Tutorial closed")
        check(b"!", "!trip")
        send(b"\x03W", b"Editing tutorial")
        send(b"\x08T", "Rev Emacs 入门".encode())
        send(quit_lesson, "已退出教程".encode())

    zh = "(import (cf extensions)) (set-default! 'ui-language 'zh-CN)"
    with editor(path, "火车", zh, size=(28, 90)) as (send, check):
        send(b"\x03W", "编辑入门".encode())
        send(b"h", "移动光标".encode())
        send(b"\x0e\x05" + submit, "改发车时间".encode())
        send(quit_lesson, "已退出教程".encode())
        send(b"\x08T", b"Try C-n C-e")
        send(quit_lesson, b"Tutorial closed")
        assert path.read_text() == "火车"

print("Interactive tutorial, exercise checks, resume, origin undo and Chinese Workbench passed")
