# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise a Scribble document without depending on Racket."""
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, undo


def mx(name):
    return b"\x1bx" + name.encode() + b"\r"


with TemporaryDirectory() as tmp:
    path = Path(tmp) / "guide.scrbl"
    source = ("#lang scribble/manual\r\n@title{Guide}\r\n"
              "@;{@section{Hidden}}\r\n@section[#:tag \"api\"]{接口 @racket[map]}\r\n"
              "@defproc[(twice [n number?]) number?]{Result.}\r\n"
              "@subsection{Example}\r\n@verbatim|{ @section{Text} }|\r\n@section{Next}\r\n")
    with editor(path, source) as (send, check):
        send(b"\x03li", b"Scheme scribble   5 definitions")
        check(b"\x1bgi" + "接口 map\r!".encode(), source.replace("@section[", "!@section["))
        check(undo + mx("imenu") + b"twice\r!", source.replace("twice", "!twice"))
        check(undo, source)
    with editor(path, "@subsec") as (send, check):
        send(b"\x05\x03l\t", b"Completed")
        check(b"", "@subsection")
    with editor(Path(tmp) / "plain.txt", source) as (send, check):
        send(mx("racket-scribble-mode") + b"\x03li", b"Scheme scribble   5 definitions")
        check(b"\x1bgiexample\r!", source.replace("@subsection", "!@subsection"))
