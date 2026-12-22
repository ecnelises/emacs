# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise interpreter detection, per-buffer indentation and TOML on a real TTY."""
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, undo


def mx(name):
    return b"\x1bx" + name.encode() + b"\r"


with TemporaryDirectory() as tmp:
    root = Path(tmp)
    for pad in ("  ", "   ", "\t"):
        code = "#!/usr/bin/env -S python3 -u\r\ndef hello():\r\n" + pad + "x = 1\r\nif x: # comment\r\n"
        with editor(root / "tool.sh", code) as (send, check):
            send(mx("syntax-info"), b"Scheme python")
            check(b"\x1b>\t!", code + pad + "!")
            check(undo + undo, code)
            send(mx("text-mode"), b"Major mode: text")
            send(mx("normal-mode"), b"Major mode: python")
            send(b"\x03,R", b"Reloaded Scheme")
            check(b"\x1b>\x10\x05\r!", code[:-2] + "\r\n" + pad + "!\r\n")
    with editor(root / "plain", "#!/bin/bash\n") as (send, check):
        send(mx("syntax-info"), b"Scheme shell")
        check(b"\x05!\x01\x0b#!/usr/bin/python3", "#!/usr/bin/python3\n")
        send(mx("syntax-info"), b"Scheme shell")
        send(mx("normal-mode"), b"Major mode: python")
        check(b"\x1b>if x:\r!", "#!/usr/bin/python3\nif x:\n    !")
    with editor(root / "notes.txt", "if one:\n  two()\nif three:") as (send, check):
        send(mx("python-mode"), b"Major mode: python")
        check(b"\x1b>\r!", "if one:\n  two()\nif three:\n  !")
    code = ("if task:\n  ready()\n  def hello(\n"
            "          name, suffix):  # suite")
    with editor(root / "multiline.py", code) as (send, check):
        check(b"\x1b>\r!", code + "\n    !")
        check(undo + undo, code)
    with editor(root / "multiline.py", code + "\n") as (send, check):
        check(b"\x1b>\t!", code + "\n    !")
    code = "if first:\n  task()\nif ready and \\\n        available:"
    with editor(root / "continued.py", code) as (send, check):
        check(b"\x1b>\r!", code + "\n  !")
    with editor(root / "demo.toml", "[package]\nname = '文'\n[[bin]]\n") as (send, check):
        send(mx("syntax-info"), b"Scheme toml   2 definitions")
        send(mx("toml-ts-mode"), b"Major mode: toml")
        check(b"\x1bgi" + b"bin\r\x01!", "[package]\nname = '文'\n![[bin]]\n")
print("Script detection, Python indentation and TOML indexing passed")
