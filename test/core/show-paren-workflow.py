# SPDX-License-Identifier: GPL-3.0-or-later
"""Inspect Show Paren on changed terminal rows, including mixed style."""
from pathlib import Path
import re
from tempfile import TemporaryDirectory

from editor_pty import editor, save


def mx(name):
    return b"\x1bx" + name.encode() + b"\r"


face = rb"\x1b\[48;5;(\d+)m"
bold = rb"\x1b\[1m" + face

with TemporaryDirectory() as tmp:
    path = Path(tmp) / "pairs.rkt"
    source = "(f [x] #\\) #;(y))\r\n[x)   \r\n"
    with editor(path, source) as (send, check):
        plain = send(b"\x06", b"1:2")
        assert b"(f [x]" in plain and not re.search(bold, plain)
        matched = send(b"\x02", b"1:1")
        colors = re.findall(bold + rb"[()]", matched)
        assert len(colors) == 2 and colors[0] == colors[1], matched
        mismatch = send(b"\x0e", b"2:1")
        bad = re.findall(bold + rb"[\[)]", mismatch)
        assert len(bad) == 2 and bad[0] == bad[1] != colors[0], mismatch
        send(mx("show-paren-local-mode"), b"Show Paren mode off")
        assert not re.search(bold, send(b"\x10", b"1:1"))
        send(b"\x151" + mx("show-paren-local-mode"), b"Show Paren mode on")
        send(b"\x06", b"1:2")
        assert re.findall(bold + rb"[()]", send(b"\x05", b"1:18")) == colors
        send(save, b"Saved")
        assert path.read_bytes() == source.encode()

    profile = """(import (cf extensions))
        (set-default! 'syntax-highlighting #f)
        (mode-default! 'racket 'show-paren-style 'mixed)"""
    source = "(outer\n" + "  body\n" * 34 + "  [inner])\n"
    with editor(path, source, profile) as (send, check):
        send(b"\x06", b"1:2")
        outside = send(b"\x02", b"1:1")
        assert re.search(face + b"outer", outside)
        assert re.search(face + b"  body", outside)
        send(b"\x1b>", b"37:1")
        inside = send(b"\x10\x06\x06", b"36:3")
        assert re.search(bold + rb"\[", inside) and not re.search(face + b"inner", inside)
        send(mx("show-paren-mode"), b"Global Show Paren mode off")
        send(b"\x06", b"36:4")
        assert not re.search(bold, send(b"\x02", b"36:3"))
        send(mx("show-paren-mode"), b"Global Show Paren mode on")
        check(b"", source)
