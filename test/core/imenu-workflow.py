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

    config = """
(import (cf extensions))
(register-bundled-package! 'imenu-list)
(define-interactive (last-outline ctx) "Return to outline" (ctx 'page 'visit "*Imenu*"))
"""
    listing = mx("imenu-list")
    visit = mx("last-outline")
    other_pane = b"\x18o"
    source = "; 中文😀\r\n(define (same x) 1)\r\n(define (same y) 2)\r\n"
    with editor(root / "outline.scm", source, config) as (send, check):
        send(listing, b"*Imenu*")
        send(b"", b"2:10  same")
        send(b"", b"3:10  same")
        send(b"no", b"Showing source")
        check(b"o" + other_pane + b"!", source.replace("same y", "!same y"))
        send(other_pane + b"o", b"Target changed")
        send(b"pn\r", b"Target changed")
        send(b"g", b"3:10  !same")
        send(b"o", b"Showing source")
        check(b"\r?", source.replace("same y", "?!same y"))
        send(other_pane, b"Split first")

    with editor(root / "narrow.rkt", "#lang racket\n" + source, config, size=(20, 84)) as (send, check):
        send(b"\x0e\x0e\x00\x1b>\x18nn", b"C-x n w to widen")
        send(listing, b"2:10  same")
        send(b"no", b"Showing source")
        check(other_pane + b"!\x18nw", "#lang racket\n" + source.replace("same y", "!same y"))

    # Reopen and refresh from a different project. A closed source must
    # never redirect the old links to a replacement at the same slot.
    a, b = root / "one", root / "two"
    for project in (a, b):
        project.mkdir()
        (project / ".projectile").touch()
    other = b / "other.org"
    other.write_text("* Other\n")
    notes = "* 甲\n** 乙\n"
    with editor(a / "original.org", notes, config, companions=[other]) as (send, check):
        switch = b"\x18bother.org\r"
        send(listing, "** 乙".encode())
        send(b"q", b"Cancelled")
        send(switch + visit, b"*Imenu*")
        send(b"g", "** 乙".encode())
        check(b"n\r!", notes.replace("**", "!**"))
        check(undo, notes)
        send(b"\x18k", b"Buffer closed")
        send(visit, b"Target buffer was closed")
        assert other.read_text() == "* Other\n"

    with editor(root / "custom.txt", text, settings + config) as (send, check):
        send(listing, "第二 😀".encode())
        check(b"n\r!", text.replace("第二", "!第二"))
    print("File outline preview, refresh, target checks, narrowing and custom providers passed")
