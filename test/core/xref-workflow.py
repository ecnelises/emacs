# SPDX-License-Identifier: GPL-3.0-or-later
"""Reference-based project edits without a language server."""
from pathlib import Path
from tempfile import TemporaryDirectory
import os

from editor_pty import editor, undo, redo, cancel

save_all = b"\x15\x18s"
replace, accept = b"\x18pq", b"\rsquared\r"
question = b"Replace? y n ! q"


def review(name, code, target, body, extra, **settings):
    with TemporaryDirectory() as tmp:
        root = Path(tmp).resolve()
        (root / ".chez-project").touch()
        main, lib = root / name, root / target
        lib.write_bytes(body.encode())
        (root / "similar.txt").write_text("square\n")
        with editor(main, code, **settings) as (send, check):
            send(b"\x13square\r\x02\x1b.", b"definition  1")
            send(b"\x1b?", b"references  2")
            send(name.encode() + b"\r", b"references  2")
            send(replace, b"Replace identifier [square]")
            send(accept, question)
            send(b"y", question)
            send(cancel, b"Cancelled")
            send(save_all, b"Saved 0 buffers")
            send(replace + b"\rtwo words\r", b"Expected one identifier")
            send(replace + b"\rsquare\r", b"Enter a different identifier")
            send(replace + accept + b"n!", b"Replaced 1 in 1")
            send(undo + save_all, b"Saved 0 buffers")
            send(replace + b"square\rsquared\ryq", b"Replaced 1 in 1")
            send(undo + save_all, b"Saved 0 buffers")
            # Pending buffer edits survive both replacement and group undo.
            send(cancel + b"\x1b>" + extra.encode() + replace + b"square\rsquared\r!",
                 b"Replaced 2 in 2 files")
            assert main.read_bytes() == code.encode() and lib.read_bytes() == body.encode()
            send(save_all, b"Saved 2 buffers")
            assert main.read_bytes() == (code.replace("square", "squared", 1) + extra).encode()
            assert lib.read_bytes() == body.replace("square", "squared", 1).encode()
            send(undo + save_all, b"Saved 2 buffers")
            assert main.read_bytes() == (code + extra).encode() and lib.read_bytes() == body.encode()
            send(redo + save_all, b"Saved 2 buffers")
            assert main.read_bytes() == (code.replace("square", "squared", 1) + extra).encode()
            assert (root / "similar.txt").read_text() == "square\n"


review("main.scm", '(display (square 3)) ; square\n"square" square-other \'square #;(square 4)\n',
       "lib.scm", "(define (square x) (* x x))\r\n#| square |#\r\n", "; local")
ruby = ("main.rb", 'puts square(3) # square\nputs "square"; square_other\n'
        'square?; square!; :square; {square: 1}; @square; @@square; $square\n',
        "runner", "#!/usr/bin/env ruby\ndef square(x)\n  x * x\nend\n", "# local")
review(*ruby)
if os.environ.get("EMACS_TEST_GRAMMAR_DIR"):
    review(*ruby, CHEZ_EDITOR_GRAMMARS=os.environ["EMACS_TEST_GRAMMAR_DIR"])
with TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    (root / ".chez-project").touch()
    broken = root / "broken.scm"
    broken.write_text("(square 1\n")
    lib = root / "lib.scm"
    lib.write_text("(define (square x) (* x x))\n")
    main = root / "main.scm"
    with editor(main, "(square 3)\n", companions=(lib,)) as (send, check):
        send(b"\x18\x1b[C\x18\x11", b"Buffer is read-only")
        send(b"\x18\x1b[C" + replace + b"square\rsquared\r!", b"Buffer is read-only")
        send(save_all, b"Saved 0 buffers")
        assert main.read_text() == "(square 3)\n"
        assert lib.read_text() == "(define (square x) (* x x))\n"
    with editor(main, "(square 3)\n") as (send, check):
        send(b"\x1b:(call-interactively 'xref-find-references-and-replace)\r", b"Replace identifier")
        send("square\r平方\r!".encode(), b"1 skipped")
        send(save_all, b"Saved 2 buffers")
        assert main.read_text() == "(平方 3)\n" and lib.read_text() == "(define (平方 x) (* x x))\n"
        assert broken.read_text() == "(square 1\n"
print("Scheme and Ruby offline definition, references, review, cancel, grouped undo and redo passed")
