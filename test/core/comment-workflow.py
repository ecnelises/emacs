# SPDX-License-Identifier: GPL-3.0-or-later
"""Run the shared comment commands through the real mark and kill ring."""
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, undo


def mx(name):
    return b"\x1bx" + name.encode() + b"\r"


all_text, dwim = b"\x18h", b"\x1b;"
line, kill, yank = b"\x18\x1b[59;5u", b"\x15" + dwim, b"\x19"

with TemporaryDirectory() as tmp:
    root = Path(tmp)
    source = "one\r\n  two\r\nthree\r\nfour\r\n"
    with editor(root / "notes.rkt", source) as (send, check):
        check(b"\x152" + line, ";; one\r\n  ;; two\r\nthree\r\nfour\r\n")
        check(b"\x1b-2" + line, source)
        check(all_text + b"\x152" + dwim,
              ";; ;; one\r\n;; ;;   two\r\n;; ;; three\r\n;; ;; four\r\n")
        check(all_text + b"\x1b-2" + dwim, source)
        check(all_text + mx("comment-region"), ";; one\r\n;;   two\r\n;; three\r\n;; four\r\n")
        check(all_text + mx("uncomment-region"), source)

    with editor(root / "code.c", "int n;\n") as (send, check):
        check(all_text + b"\x03\x03", "/* int n; */\n")
        check(all_text + mx("comment-or-uncomment-region"), "int n;\n")
        check(b"\x1b<\x00\x05\x07" + mx("comment-region"), "/* int n; */\n")

    with editor(root / "back.py", "a\nb\nc\nd\n") as (send, check):
        check(b"\x1b>\x1b-" + line + b"\x152" + line, "a\n# b\n# c\n# d\n")
        check(b"\x0e" + line, "a\n# b\nc\n# d\n")

    with editor(root / "mixed.scm", "; x\n ;; y\n") as (send, check):
        check(all_text + line, "x\n y\n")
        check(undo, "; x\n ;; y\n")

    profile = """(import (cf extensions))
      (mode-default! 'scheme 'comment-column 12)"""
    source = '(f ";")     ; 中文\r\n(g)\r\n'
    with editor(root / "program.scm", source, profile) as (send, check):
        check(dwim + "新".encode(), '(f ";")     ; 新中文\r\n(g)\r\n')
        check(kill, '(f ";")\r\n(g)\r\n')
        check(b"\x0e\x05" + yank + dwim, '(f ";")\r\n(g)         ; 新中文\r\n')
        check(mx("comment-kill"), '(f ";")\r\n(g)\r\n')
        check(undo, '(f ";")\r\n(g)         ; 新中文\r\n')

    source = 'a  // first\r\nb\r\nc\t/* second */ + d\r\n'
    with editor(root / "code.cpp", source) as (send, check):
        check(b"\x153" + dwim, 'a\r\nb\r\nc + d\r\n')
        check(undo, source)
        check(b"\x1b>" + yank, source + "  // first\r\n\t/* second */")

    source = '(* open\r\n (* middle *)\r\n end *) let v = {x|(*|x} (* note *)\r\n'
    with editor(root / "nested.ml", source) as (send, check):
        check(b"\x153" + dwim, source.replace(" (* note *)", ""))
        check(undo, source)
        send(kill, b"No complete comment")
        check(b"", source)

    source = "An example: `<!-- not a comment -->` <!-- real -->\n"
    with editor(root / "notes.md", source) as (send, check):
        check(kill, source.replace(" <!-- real -->", ""))
        check(undo, source)
        check(b"\x00\x1bf" + dwim, source.replace("An", "<!-- An -->", 1))
        check(undo, source)

    with editor(root / "sheet.css", "a { color: red; }\r\n") as (send, check):
        check(all_text + dwim, "/* a { color: red; } */\r\n")
        check(all_text + dwim, "a { color: red; }\r\n")

print("Comment regions, counted lines, lexical context, kill and yank passed")
