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
        next_heading = b"\x03\x0e"
        check(b"\x1b<" + next_heading * 2 + b"!", source.replace("@section[", "!@section["))
        check(undo + b"\x1b<\x153" + next_heading + b"!", source.replace("@subsection", "!@subsection"))
        check(undo + b"\x03\x15\x03\x06!", source.replace("@section{Next", "!@section{Next"))
        check(undo + b"\x03\x02\x03@!", source[:source.index("@section[")] + "!@section{Next}\r\n")
        check(undo, source)
    refs = ('@;{@secref["api"]}\r\n@secref["api" #:doc "other"]\r\n'
            '@secref[#:doc "other" "api"]\r\n@verbatim|{@secref["api"]}|\r\n'
            '@seclink["api"]{Go @bold{here}} and @Secref["api"].\r\n')
    with editor(path, source + refs) as (send, check):
        check(b"\x1bn!", source + refs.replace("@seclink", "!@seclink"))
        check(undo + b"\x1b>\x1bp!", source + refs.replace("@Secref", "!@Secref"))
        here = b"\x1b<\x1bn" + b"\x06" * 26
        check(undo + here + b"\x03\x0f!", source.replace("@section[", "!@section[") + refs)
        check(undo + b"\x1b,!", source + refs[:refs.index("@seclink") + 26] + "!" +
              refs[refs.index("@seclink") + 26:])
        check(undo + b"\x1b<\x03\x13iText", "@italic{Text}" + source + refs)
    with editor(path, source + '@section[#:tag "api"]{Again}\n' + refs) as (send, check):
        send(b"\x1bn\x03\x0f", b"Ambiguous Scribble section tag")
    with editor(path, "示例 @x{Y}|}|@ Z") as (send, check):
        check(b"\x18h\x03\x13c", "@tt||{示例 @x{Y}|}|@ Z}||")
        check(undo + b"\x18h\x03\x13b", "@bold{示例 @x{Y}|}|@ Z}")
        check(undo + b"\x07\x1b<\x03\x13sapi", '@secref["api"]示例 @x{Y}|}|@ Z')
    with editor(path, 'api"v1') as (send, check):
        check(b"\x18h\x03\x13s", '@secref["api\\"v1"]')
    with editor(path, "@itemlist[\r\n@item{Text}\r\n]\r\n") as (send, check):
        indented = "@itemlist[\r\n  @item{Text}\r\n]\r\n"
        check(b"\x0e\t", indented)
        check(undo + b"\x18h\x1b\x1c", indented)
        check(b"\x07\x1b<\x05\r@item{Another}", "@itemlist[\r\n  @item{Another}\r\n  @item{Text}\r\n]\r\n")
    with editor(path, "@subsec") as (send, check):
        send(b"\x05\x03l\t", b"Completed")
        check(b"", "@subsection")
    with editor(Path(tmp) / "plain.txt", source) as (send, check):
        send(mx("racket-scribble-mode") + b"\x03li", b"Scheme scribble   5 definitions")
        check(b"\x1bgiexample\r!", source.replace("@subsection", "!@subsection"))
