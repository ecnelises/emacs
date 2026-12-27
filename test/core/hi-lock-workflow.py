# SPDX-License-Identifier: GPL-3.0-or-later
"""Check live Hi Lock ranges and command bindings in the terminal."""
import json
from pathlib import Path
import re
from tempfile import TemporaryDirectory

from editor_pty import editor, cancel, undo, save


hi = b"\x1bsh"
face = rb"\x1b\[48;5;\d+m"


def mx(name):
    return b"\x1bx" + name.encode() + b"\r"


with TemporaryDirectory() as tmp:
    root = Path(tmp)
    path = root / "sample.scm"
    source = "ok? ok?1 x-ok? ok?\r\n(define n 123)\r\n"
    with editor(path, source) as (send, check):
        shown = send(hi + b".", b"Highlighted ok? with hi-yellow")
        assert len(re.findall(face + rb"ok\?", shown)) == 2, shown[-600:]
        changed = send(b"x", b"1:2")
        assert b"xok?" in changed and len(re.findall(face + rb"ok\?", changed)) == 1
        restored = send(undo, b"Undo")
        assert len(re.findall(face + rb"ok\?", restored)) == 2
        send(b"\x151" + hi + b"r", b"Highlight regexp")
        send(b"n \\([0-9]+\\)\r", b"Highlight face")
        shown = send(b"hi-blue\r", b"with hi-blue")
        assert re.search(face + b"123", shown)
        send(hi + b"u", b"Unhighlight")
        send(b"hi-blue\r", b"Unhighlighted")
        off = send(mx("hi-lock-mode"), b"Hi Lock mode off")
        assert not re.search(face + rb"ok\?", off)
        on = send(mx("hi-lock-mode"), b"Hi Lock mode on")
        assert re.search(face + rb"ok\?", on)
        send(b"\x15" + hi + b"u", b"Removed all highlights")
        send(hi + b"u", b"No Hi Lock highlights")
        send(save, b"Saved")
        assert path.read_bytes() == source.encode()
    config = """(import (cf extensions))
        (set-default! 'syntax-highlighting #f)
        (set-default! 'hi-lock-auto-select-face #t)
        (mode-default! 'text 'hi-lock-patterns '((regexp "123" hi-blue)))"""
    path = root / "plain.txt"
    with editor(path, "One    Two\none two\nONE TWO\nx 123 aa aa\n", config) as (send, check):
        shown = send(mx("global-hi-lock-mode"), b"Global Hi Lock mode on")
        assert re.search(face + b"123", shown)
        shown = send(hi + b"pone two\r", b"with hi-yellow")
        assert re.search(face + b"One    Two", shown) and re.search(face + b"one two", shown)
        assert not re.search(face + b"ONE TWO", shown)
        marked = send(b"\x18wlaa\r", b"with hi-pink")
        assert re.search(face + b"x 123 aa aa", marked)
        send(hi + b"r[\r", b"Invalid regular expression")
        send(hi + b"r" + cancel, b"cancelled")
        shown = send(b"\x15\x18wr", b"Removed all highlights")
        assert not re.search(face + b"x 123 aa aa", shown)
    large = "first\n" + "unchanged 123\n" * 5400 + "tail ok\n"
    with editor(path, large, config) as (send, check):
        send(hi + b"rtail\r", b"with hi-yellow")
        shown = send(b"\x1b>", b"5403:1")
        assert re.search(face + b"tail", shown)
        check(b"tail", large + "tail")
        check(undo, large)
    for suffix, header, left, right in [
        ("scm", "", ";; ", ""),
        ("rkt", "#lang racket/base\r\n", ";; ", ""),
        ("scrbl", "#lang scribble/manual\r\n", "@; ", ""),
        ("ml", "", "(* ", " *)"),
        ("md", "", "<!-- ", " -->"),
        ("md", "---\r\ntitle: 示例\r\n---\r\n", "<!-- ", " -->"),
        ("css", "", "/* ", " */"),
        ("py", "#!/usr/bin/env python3\r\n", "# ", ""),
    ]:
        path = root / ("规则." + suffix)
        source = header + "Foo abc\r\n"
        options = """(import (cf extensions))
           (set-default! 'hi-lock-mode #t)
           (set-default! 'hi-lock-patterns '((symbol "(*)--*/" hi-green) (regexp "Foo" hi-pink)))"""
        with editor(path, source, options) as (send, check):
            send(hi + b"w", b"Wrote 2 Hi Lock patterns")
            send(save, b"Saved")
            written = path.read_bytes().decode()
            assert written.startswith(header + left + "Hi-lock: ")
            lines = written[len(header):].split("\r\n")
            assert len(lines) == 4 and lines[-2:] == ["Foo abc", ""]
            raw = lines[0][len(left + "Hi-lock: "):len(lines[0]) - len(right)]
            assert json.loads(raw) == ["symbol", "(*)--*/", "hi-green", 0]
            assert not right or right.strip() not in raw
            check(undo, source)
        with editor(path, written) as (send, check):
            shown = send(hi + b"f", b"Read 2 Hi Lock patterns")
            assert re.search(face + b"Foo", shown)
            send(b"\x15" + hi + b"u", b"Removed all highlights")
            send(b"\x18wi", b"Read 2 Hi Lock patterns")
            send(b"\x18wb", b"No interactive Hi Lock patterns")
            send(save, b"Saved")
            assert path.read_bytes() == written.encode()
    path = root / "read.scm"
    saved = ';; Hi-lock: ["regexp","Foo","hi-yellow",0]\nFoo\n'
    with editor(path, saved) as (send, check):
        send(hi + b"f", b"Read 1 Hi Lock pattern")
        bad = ';; Hi-lock: ["regexp","[","hi-blue",0]\n'
        check(b"\x1b>\x1b[200~" + bad.encode() + b"\x1b[201~", saved + bad)
        send(hi + b"f", b"Invalid Hi Lock pattern at line 3")
        send(hi + b"u", b"Unhighlight")
        send(b"\r", b"Unhighlighted Foo")
    exclude = "(import (cf extensions)) (set-default! 'hi-lock-exclude-modes '(scheme))"
    with editor(path, saved, exclude) as (send, check):
        send(hi + b"f", b"excludes Hi Lock comments")
    for invalid in ['#.(display "never")', '["symbol","x","unknown",0]',
                    '["symbol","x","hi-blue",1]', '["regexp","x","hi-blue",-1]']:
        with editor(path, ";; Hi-lock: " + invalid + "\n") as (send, check):
            send(hi + b"f", b"Invalid Hi Lock pattern at line 1")
            send(hi + b"u", b"No Hi Lock highlights")
