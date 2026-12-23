# SPDX-License-Identifier: GPL-3.0-or-later
"""Run keyboard macros via the same keys as interactive editing."""
from pathlib import Path
from tempfile import TemporaryDirectory
from editor_pty import editor, cancel


def mx(name):
    return b"\x1bx" + name.encode() + b"\r"


start, end, replay = b"\x18(", b"\x18)", b"\x18e"
f3, f4, prefix = b"\x1bOR", b"\x1bOS", b"\x18\x0b"
first, last, line = b"\x1b<", b"\x1b>", b"\x05\x0e\x01"
with TemporaryDirectory() as tmp:
    path = Path(tmp) / "sample.txt"
    with editor(path, "ab\ncd\nef\ngh\n") as (send, check):
        send(start, b"Defining keyboard macro")
        send(b"# \x05!" + line + end, b"Keyboard macro defined")
        check(b"\x153" + replay, "# ab!\n# cd!\n# ef!\n# gh!\n")
    with editor(path, "a\nb\nc\n") as (send, check):
        check(f3 + f3 + b". " + line + f4 + f4, "0. a\n1. b\n2. c\n")
        send(prefix + b"nnumber-lines\r", b"Named macro number-lines")
        check(first + mx("number-lines"), "3. 0. a\n1. b\n2. c\n")
        check(prefix + b"nnumbers\r" + first + start + b"*" + end +
              b"\x18h" + prefix + b"r", "**3. 0. a\n*1. b\n*2. c\n")
    with editor(path, "a1 a2 a3") as (send, check):
        check(start + b"\x13a\r+" + end + b"\x152" + replay, "a+1 a+2 a+3")
        check(first + start + b"\x1b%a\rb\r." + end + replay, "b+1 b+2 a+3")
        check(start + b"X" + cancel + first + replay, "b+1 bX+2 b+3")
    # GNU stops a repeated macro at the first beginning/end-of-buffer
    # error instead of typing the rest of the repetitions in place.
    with editor(path, "123") as (send, check):
        check(start + b"\x06x" + end + b"\x15100" + replay, "1x2x3x")
    with editor(path, "") as (send, check):
        check(start + b"\x153X" + end + replay, "XXXXXX")
        check(start + b"\x15" + prefix + b"\t" + end + replay, "XXXXXX04")
        check(prefix + b"\x10" + replay, "XXXXXX04XXX")
        check(start + "北京".encode() + end + replay, "XXXXXX04XXX北京北京")
