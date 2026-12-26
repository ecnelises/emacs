# SPDX-License-Identifier: GPL-3.0-or-later
"""Distinguish real pairs from literal delimiters through the terminal."""
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, undo


end, back, erase = b"\x1b>", b"\x02", b"\x7f"

with TemporaryDirectory() as tmp:
    root = Path(tmp)

    def edit(suffix, prefix, tail, keys, expected):
        with editor(root / ("sample." + suffix), prefix + tail) as (_, check):
            check(end + back * len(tail) + keys, prefix + expected)

    for suffix, prefix, tail in [
        ("scm", "; comment ", ""),
        ("scm", "#| (* #| inner |#\n  ", " |#"),
        ("rkt", '#lang racket\r\n#px"α', '"'),
        ("rkt", "#<<END\ntext ", "\nEND"),
        ("rkt", "|symbol ", "|"),
        ("ml", "(* outer\n (* inner ", " *) *)"),
        ("ml", "let s = {tag|\n", "|tag}"),
        ("ml", 'let s = "α', '"'),
    ]:
        edit(suffix, prefix, tail, b"(", "(" + tail)
        edit(suffix, prefix, ")" + tail, b")!", ")!)" + tail)
        edit(suffix, prefix, "()" + tail, b"\x06" + erase, ")" + tail)

    # Backspace still deletes a real empty pair, and a literal quote
    # or comment terminator already at point is consumed just once.
    for suffix in ("scm", "rkt", "ml"):
        edit(suffix, "", "", b"(!", "(!)")
        edit(suffix, "", "()", b"\x06" + erase + b"!", "!")
        edit(suffix, '"abc', '"', b'"!', '"!')
        edit(suffix, '"', '"', b'\\"!', '\\"!"')
    edit("scm", "#\\", "", b"(", "(")
    edit("scm", "#\\", "()", b"\x06" + erase, ")")
    edit("scm", "#; ", "", b"(", "()")
    edit("rkt", "#| text |# ", "", b"[", "[]")
    edit("rkt", "#<<END\nbody\nEND\n", "", b"(", "()")
    edit("ml", "let f' x = f'", "", b"(", "()")
    edit("ml", "let c = '", "", b"('", "('")
    edit("ml", "let c = '('", "", b"(", "()")
    edit("ml", "let s = ", "", b"{tag|(|tag}!", "{tag|(|tag}!")
    edit("ml", "let s = ", "", b"{%sql|(|}!", "{%sql|(|}!")
    edit("ml", "", "", b"(* a ( b *)!", "(* a ( b *)!")
    edit("ml", "let xs = [\n  1;\n", "      ", b"\x05]!", "]!")

    # Removing and undoing the opening delimiter must invalidate the
    # cached reader state used by both self insertion and backspace.
    notes = "#|\n" + "ignored\n" * 3000
    with editor(root / "memo.scm", notes + "()") as (_, check):
        check(end + back + erase, notes + ")")
        check(undo + b"\x1b<\x152\x04" + end + back + erase, notes[2:])
        check(undo * 2 + end + b"(", notes + "()(")

print("Pairing, literal delimiters, backspace and undo passed")
