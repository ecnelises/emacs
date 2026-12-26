# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise Imenu without Consult and with the shared multi-buffer picker."""
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import cancel, editor, scheme, undo


def mx(name):
    return b"\x1bx" + name.encode() + b"\r"


menu, multi = b"\x1bgi", b"\x1bgI"
with TemporaryDirectory() as tmp:
    root = Path(tmp)
    profile = root / "minimal.scm"
    profile.write_text((scheme / "init.scm").read_text().replace(
        "(define workbench-enabled? #t)", "(define workbench-enabled? #f)"))
    text = "; 中文😀\r\n(define-values (first second) (values 1 2))\r\n"
    with editor(root / "simple.scm", text, CHEZ_EDITOR_PROFILE=str(profile)) as (send, check):
        check(menu + b"second\r!", text.replace("second", "!second"))
        check(undo + mx("imenu") + b"first\r!", text.replace("first", "!first"))

    source = "#lang racket\n(define (same a) a)\n; ignored\n(define (same b) b)\n"
    with editor(root / "defs.rkt", source) as (send, check):
        check(mx("imenu") + b"4:10 same\r!", source.replace("same b", "!same b"))
    with editor(root / "defs.rkt", source) as (send, check):
        send(b"\x0e\x0e\x0e\x00\x05\x18nn", b"C-x n w to widen")
        check(mx("imenu") + b"same\r!\x18nw", source.replace("same b", "!same b"))
    notes = "中文\n===\n~~~scheme\n(define hidden 1)\n~~~\n### End ###\n"
    with editor(root / "notes.md", notes) as (send, check):
        send(mx("imenu"), b"End")
        check(cancel + b"!", "!" + notes)

    other = root / "sample.ml"
    other.write_text("module M = struct\n  let calculate x = x + 1\nend\n")
    with editor(root / "notes.md", notes, companions=[other]) as (send, check):
        check(multi + b"sample calculate\r!", other.read_text().replace("calculate", "!calculate"), other)
        check(b"\x1b,!", "!" + notes)

    settings = r"""
(import (only (cf runtime) mode-default!))
(mode-default! 'text 'imenu-generic-expression
  '(("Part" "^Section: \\([^\r\n]+\\)" 1)
    (#f "^Task: \\([^\r\n]+\\)" 1)))
"""
    text = "Task: 描述\r\nSection: 第二 😀\r\nTask: final"
    with editor(root / "notes.txt", text, settings) as (_, check):
        check(mx("imenu") + "part 第二\r!".encode(), text.replace("第二", "!第二"))
        check(undo + menu + b"final\r!", text.replace("final", "!final"))
    provider = settings + """
(mode-default! 'text 'imenu-create-index-function
  (lambda (text) (list (cons (string-length text) "Tail") (cons 0 "Head"))))
"""
    with editor(root / "notes.txt", text, provider) as (_, check):
        check(menu + b"tail\r!", text + "!")
    with editor(root / "bad.txt", "safe", settings + """
(mode-default! 'text 'imenu-create-index-function (lambda (s) '((100 . "bad"))))
""") as (send, check):
        send(mx("imenu"), b"offset . name")
        check(b"!", "!safe")
    with editor(root / "empty.txt", "no definitions") as (send, check):
        send(mx("imenu"), b"No definitions or headings")
        check(b"!", "!no definitions")
