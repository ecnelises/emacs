# SPDX-License-Identifier: GPL-3.0-or-later
"""Round trip embedded source without losing Markdown margins or point."""
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, save, undo


def mx(name):
    return b"\x1bx" + name.encode() + b"\r"


edit, commit, abort = b"\x03'", b"\x03\x03", b"\x03\x0b"
all_text, reindent, switch = b"\x18h", b"\x1b\x1c", b"\x18b"
down, end = b"\x0e", b"\x1b>"
tick = "\x60\x60\x60"
with TemporaryDirectory() as tmp:
    path = Path(tmp) / "sample.md"
    for tag, code, expected in [
        ("scheme", "(define (f x)\n(+ x 1))\n", "(define (f x)\n  (+ x 1))\n"),
        ("dune", "(library\n(name sample))\n", "(library\n (name sample))\n"),
        ("rkt test", "#lang racket\n(module+ test\n(display 2))\n",
         "#lang racket\n(module+ test\n  (display 2))\n"),
        ("{.ocaml #sample}", "module M = struct\nlet x =\n1\nend\n",
         "module M = struct\n  let x =\n    1\nend\n"),
    ]:
        before, after = "~~~" + tag + "\n", "~~~~   \nText\n"
        raw = before + code + after
        with editor(path, raw) as (send, check):
            send(edit, b"Edit Markdown source")
            send(all_text + reindent + commit, b"Markdown source edit finished")
            check(b"", before + expected + after)
            check(undo, raw)

    raw = f">   {tick}scheme example\r\n>   (foo)\r\n>\r\n>   (bar)\r\n>   {tick}  \r\n"
    with editor(path, raw) as (send, check):
        # Enter in the middle of (foo). Apply once, then discard the
        # later edits. Applying to the parent does not write its file.
        send(down + b"\x156\x06" + edit + b"X" + save, b"Applied to Markdown buffer")
        assert path.read_bytes() == raw.encode()
        send(b"discard" + abort, b"Markdown source edit cancelled")
        check(b"", raw.replace("(foo)", "(fXoo)"))
        check(undo, raw)
    with editor(path, raw) as (send, check):
        send(edit + b"new\r" + edit, b"Markdown source edit finished")
        check(b"!", raw.replace(">   (foo)", ">   new\r\n>   !(foo)"))
        check(undo + undo, raw)

    # The user's text must not accidentally close its own code block.
    for marker in (tick, "~~~"):
        raw = f"  {marker}plain\r\n  {marker}  \r\n"
        text = marker + marker[0]
        longer = text + marker[0]
        with editor(path, raw) as (send, check):
            send(edit + text.encode() + save, b"Applied to Markdown buffer")
            send(b"\rdata" + edit, b"Markdown source edit finished")
            check(b"!", f"  {longer}plain\r\n  {text}\r\n  data!\r\n  {longer}  \r\n")

    raw = "~~~racket\n(define x 1)\n~~~\n"
    with editor(path, raw) as (send, check):
        send(edit + b"pending" + switch + b"sample.md\r", b"1/2")
        send(edit, b"Continued Markdown source edit")
        send(switch + b"sample.md\r", b"1/2")
        send(end + b"extra" + switch + b"*Markdown Src racket*\r", b"2/2")
        send(commit, b"Markdown buffer changed")
        send(abort, b"Markdown source edit cancelled")
        check(b"", raw + "extra")
    for text in ("~~~scheme\n(foo)\n", "paragraph\n", "    ~~~\n"):
        with editor(path, text) as (send, check):
            send(mx("markdown-edit-code-block"), b"closed Markdown code fence")
            check(b"!", "!" + text)

print("Markdown source modes, prefix preservation, guarded apply, exit and abort passed")
