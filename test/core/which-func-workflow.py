# SPDX-License-Identifier: GPL-3.0-or-later
"""Observe the mode line and header while moving, editing and switching buffers."""
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, undo


def mx(name):
    return b"\x1bx" + name.encode() + b"\r"


toggle = mx("which-function-mode")
current = mx("which-function")
prev_line, next_line = b"\x10", b"\x0e"
settings = """
(import (only (cf extensions) set-default! mode-default!))
(set-default! 'which-function-mode #t)
(set-default! 'which-func-unknown "outside")
"""
with TemporaryDirectory() as tmp:
    root = Path(tmp)
    path = root / "例.rkt"
    source = ("#lang racket\r\n(define (outer x)\r\n  (define ((inner f) y) (f y))\r\n"
              "  #;(define ignored 0)\r\n  '(define hidden 0)\r\n  (inner x))\r\n"
              "(define (next v) v)\r\n")
    with editor(path, source) as (send, check):
        send(toggle, b"Which Function mode on")
        send(next_line, b"[outer]")
        send(next_line + b"\x06\x06", b"[inner]")
        send(next_line, b"[outer]")
        send(next_line * 3, b"[next]")
        send(toggle, b"Which Function mode off")
        send(current, b"[next]")
        send(b"\x15" + b"0" + toggle, b"Which Function mode off")
        check(b"\x01!", source.replace("(define (next", "!(define (next"))

    # Renaming a declaration updates the index. Both undo and narrowing
    # change the visible revision without changing the document identity.
    with editor(path, source, settings) as (send, _):
        send(next_line, b"[outer]")
        send(b"\x159\x06z", b"[zouter]")
        send(undo, b"[outer]")
        send(b"\x01" + next_line + b"\x00\x05\x18nn", b"C-x n w to widen")
        send(b"\x07\x1b<", b"[outside]")
        send(b"\x06\x06", b"[inner]")
        send(b"\x18nw\x1b<", b"[outside]")

    other = root / "sample.ml"
    other.write_text("module M = struct\n  let calculate x =\n    x + 1\nend\n")
    notes = "中文\n===\n~~~scheme\n(define hidden 1)\n~~~\n### End ###\nbody"
    with editor(root / "notes.md", notes, companions=[other]) as (send, _):
        send(toggle, "[中文]".encode())
        send(next_line * 5, b"[End]")
        send(b"\x18\x1b[C", b"[M]")
        send(next_line * 2, b"[calculate]")
        send(b"\x18\x1b[D", b"[End]")
        send(b"\x183\x18o\x1b<", "[中文]".encode())
        send(b"\x18o" + current, b"[End]")

    with editor(root / "tasks.org", "* First\nbody\n* Second\ntext\n", settings + """
(set-default! 'which-func-display 'header)
""") as (send, _):
        send(next_line * 2, b"[Second]")
        send(prev_line, b"[First]")

    # Mode filters affect automatic labels. Explicit queries still work.
    with editor(root / "demo.scm", "(define answer 42)\n", settings + """
(set-default! 'which-func-modes '(ocaml))
""") as (send, _):
        assert b"[answer]" not in send(b"\x06\x18\x13", b"Saved")
        send(current, b"[answer]")

    with editor(root / "parts.txt", "Start\nSection: Demo\ntext\n", settings + r"""
(mode-default! 'text 'imenu-generic-expression '((#f "^Section: \\([^\n]+\\)" 1)))
(set-default! 'mode-line-format '(buffer which-func position))
""") as (send, _):
        send(next_line, b"[Demo]")
        send(prev_line, b"[outside]")

    with editor(path, source, settings + """
(import (only (cf extensions) define-interactive insert! which-function))
(define-interactive (insert-owner ctx) "Insert the enclosing definition."
  (insert! (or (which-function) "none")))
""") as (_, check):
        check(next_line * 2 + b"\x06\x06" + mx("insert-owner"),
              source.replace("  (define ((inner", "  inner(define ((inner"))

    # The redisplay path must not invoke a user indexing procedure.
    with editor(root / "custom.txt", "hello\nworld", settings + r"""
(mode-default! 'text 'imenu-create-index-function
  (lambda (s)
    (call-with-output-file "called" (lambda (p) (display "yes" p)) 'replace)
    '((0 . "Head") (6 . "Tail"))))
""") as (send, _):
        send(next_line + b"\x18\x13", b"Saved")
        assert not (root / "called").exists()
        send(current, b"[Tail]")
        assert (root / "called").read_text() == "yes"
        (root / "called").unlink()
        send(prev_line, b"[Head]")
        assert not (root / "called").exists()
        send(b"X", b"[outside]")
        assert not (root / "called").exists()
        send(undo, b"[Head]")
