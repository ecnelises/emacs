# SPDX-License-Identifier: GPL-3.0-or-later
"""Observe idle documentation, lookup on demand and return from *eldoc*."""
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor


def mx(name):
    return b"\x1bx" + name.encode() + b"\r"


lookup = mx("eldoc-print-current-symbol-info")
docs = mx("eldoc-doc-buffer")
local = mx("eldoc-mode")
global_mode = mx("global-eldoc-mode")
with TemporaryDirectory() as tmp:
    root = Path(tmp)
    source = ";; Return the sum.\r\n(define (sum x y) (+ x y))\r\n(sum 35 7)"
    with editor(root / "例.scm", source) as (send, check):
        send(b"\x1b>\x02", b"[argument 2]")
        page = send(docs, b"q return")
        assert b"Return the sum." in page and b"*eldoc*" in page, page[-600:]
        send(b"q" + local, b"ElDoc mode off")
        send(lookup, b"[argument 2]")
        send(global_mode, b"Global ElDoc mode off")
        send(global_mode, b"Global ElDoc mode on")
        send(local, b"ElDoc mode on")
        check(b"8", source[:-1] + "8)")

    # Reusing the buffer from another position changes both its contents
    # and the return destination. Narrowing excludes the outer definition.
    with editor(root / "sum.rkt", "#lang racket\n" + source) as (send, check):
        send(b"\x1b>\x02" + docs, b"q return")
        send(b"\x18\x1b[D", b"sum.rkt")
        send(b"\x01\x00\x05\x18nn", b"C-x n w to widen")
        send(b"\x07\x1b>\x02" + lookup, b"No documentation at point")
        send(b"\x18nw\x1b>\x02" + docs, b"q return")
        send(b"q" + lookup, b"[argument 2]")
        check(b"8", "#lang racket\n" + source[:-1] + "8)")

    with editor(root / "例.ml", "let values = List.map succ nums") as (send, _):
        send(b"\x05", b"[argument 2]")
        page = send(docs, b"q return")
        assert b"val List.map" in page and b"'a list -> 'b list" in page
        send(b"q" + lookup, b"[argument 2]")

    config = """
    (import (only (cf extensions) mode-default!))
    (mode-default! 'text 'eldoc-idle-delay 0)
    (mode-default! 'text 'eldoc-documentation-functions
      (list (lambda (mode text point)
              (and (> point 0) (format "Position ~a\\nMore details" point)))))
    """
    with editor(root / "custom.txt", "αβγ", config) as (send, _):
        send(b"\x05", b"Position 3")
        page = send(docs, b"q return")
        assert b"More details" in page
        send(b"q\x01" + lookup, b"No documentation at point")
