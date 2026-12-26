# SPDX-License-Identifier: GPL-3.0-or-later
"""Consult actions must preserve source identity, filtering and undo."""
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import cancel, editor, undo

lines, multi = b"\x1bsl", b"\x1bsL"
menu, export = b"\n", b"\ne"
switch, finish = b"\x18b", b"\x03\x03"
replace = b"\x1bxreplace-string\r"
save_all = b"\x18s!"
query = "文档 BETA !old".encode()

with TemporaryDirectory() as tmp:
    root = Path(tmp)
    path = root / "notes.txt"
    text = "beta 文档 一\r\nbeta old 文档\r\n😀 文档 beta 二\r\n"
    with editor(path, text) as (send, check):
        send(lines + query + b"\x0e" + menu, b"Line actions")
        send(b"p", b"Preview notes.txt")
        send(b"back\r", b"Lines 2/2  Filter: " + query)
        send(menu + b"b", b"Lines 2/2  Filter: " + query)
        check(b"\r!", text.replace("😀", "!😀"))
        check(undo, text)
    with editor(path, text) as (send, check):
        send(lines + query + b"\x0e" + menu + b"w", b"Copied")
        check(b"\x19", "😀 文档 beta 二" + text)
    with editor(path, text) as (send, check):
        send(b"\x06" + lines + query + menu + b"p", b"Preview notes.txt")
        send(cancel, b"Cancelled")
        check(b"!", "b!" + text[1:])
    with editor(path, text) as (send, check):
        send(lines + query + menu + b"o", b"Lines")
        check(b"!", "!" + text)
    print("Consult preview, query and selection restoration, copy, cancellation and other window passed")

    with editor(path, text) as (send, check):
        send(lines + query + export, b"2 matching lines")
        send(b"e", b"Edit line text")
        send(replace + b"beta\rgo\r" + finish, b"Updated 2 lines in 1 buffer")
        check(b"", "go 文档 一\r\nbeta old 文档\r\n😀 文档 go 二\r\n")
        check(undo, text)
    with editor(path, "a\nb\n") as (send, check):
        send(lines + export, b"2 matching lines")
        send(b"n\r", b"Occurrence")
        check(b"!", "a\n!b\n")
    with editor(path, text) as (send, check):
        other = root / "second.txt"
        other.write_text("文档 beta\n文档 beta old\n")
        send(b"\x18\x06" + bytes(other) + b"\r" + multi + query + export, b"3 matching lines")
        send(b"e" + replace + b"beta\rgo\r" + finish, b"Updated 3 lines in 2 buffers")
        send(save_all, b"Saved 2 buffers")
        assert other.read_text() == "文档 go\n文档 beta old\n"
        assert path.read_bytes() == "go 文档 一\r\nbeta old 文档\r\n😀 文档 go 二\r\n".encode()
        send(undo + save_all, b"Saved 2 buffers")
        assert other.read_text() == "文档 beta\n文档 beta old\n"
        assert path.read_bytes() == text.encode()
        send(multi + b"notes.txt beta !old" + export, b"2 matching lines")
        check(b"n\r!", text.replace("😀", "!😀"))
    print("Full Orderless line export, CRLF, multi-buffer edit, refreshable file labels and one undo passed")

    many = "".join(f"row {i} abc\n" for i in range(202))
    with editor(path, many) as (send, check):
        send(lines + b"abc", b"Lines 1/202 (first 200)")
        send(export, b"202 matching lines")
        send(b"e" + replace + b"abc\rxyz\r" + finish, b"Updated 202 lines")
        check(b"", many.replace("abc", "xyz"))
        check(undo, many)
    with editor(path, "abc\n" * 10001) as (send, check):
        send(lines + b"abc" + export, b"Too many matching lines")
        check(b"!", "!" + "abc\n" * 10001)
    with editor(path, "abc\nnot abc\n") as (send, check):
        send(lines + b"abc !not" + export, b"1 matching line ")
        send(switch + b"notes.txt\r", b"1/2")
        send(b"\x1b>abc\r" + switch + b"*Occur*\r", b"2/2")
        send(b"e", b"Source changed. Press g")
        send(b"g", b"2 matching lines")
        check(b"n\r!", "abc\nnot abc\n!abc\n")
    # A source can also change *after* switching Occur to edit mode.
    # The other document must not receive half the requested edits.
    with editor(path, "abc\ny\n") as (send, check):
        other.write_text("key abc\n")
        send(b"\x18\x06" + bytes(other) + b"\r" + multi + b"abc" + export, b"2 matching lines")
        send(b"e" + replace + b"abc\rnew\r", b"Replaced 2")
        send(switch + b"notes.txt\r", b"1/3")
        send(b"\x1b>late\r" + switch + b"*Occur*\r", b"3/3")
        send(finish, b"Source closed, changed or narrowed")
        send(b"\x03\x0b", b"Occur closed")
        send(save_all, b"Saved 1 buffer")
        assert path.read_bytes() == b"abc\ny\nlate\n"
        assert other.read_bytes() == b"key abc\n"
    with editor(path, "abc\nabc\n") as (send, check):
        send(b"\x00\x05\x18nn" + lines + b"abc" + export, b"1 matching line ")
        send(b"e", b"Widen narrowed sources")
        send(b"q", b"Occur closed")
        check(b"\x18nw", "abc\nabc\n")
    print("Exports beyond the picker window, upper bound, stale refresh and narrowing passed")
