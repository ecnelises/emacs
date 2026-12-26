# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise repeated M-/ with GNU 31.1 -Q examples and isolated live buffers."""
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, undo

expand = b"\x1b/"
end = b"\x1b>"
open_file = b"\x18\x06"
with TemporaryDirectory() as tmp:
    root = Path(tmp)
    doc = root / "note.txt"
    for source, results in [
        ("Food FOOBAR fo", ["foobar", "food", "fo"]),
        ("Food FOOBAR Fo", ["Foobar", "Food", "Fo"]),
        ("Flame flow FLOW FL", ["FLOW", "FLAME", "FL"]),
        ("Foobar foobar fooBar fo", ["fooBar", "fo"]),
        ("FooBar Fo", ["FooBar"]),
        ("fooBar Fo", ["Foobar"]),
        ("foo-bar foo_baz fo", ["foo_baz", "foo-bar"]),
        ("中😀 中国文字 中国", ["中国文字"]),
        ("Éclair éc", ["éclair"]),
    ]:
        with editor(doc, source) as (send, check):
            for k in range(1, len(results) + 1):
                # C-x C-s is itself a command. Start each cycle at
                # the original text to avoid counting through a save.
                check(end + expand * k, source.rsplit(" ", 1)[0] + " " + results[k - 1])
                check(undo * k, source)
    with editor(doc, "food fooBar fo") as (send, check):
        send(end + expand + b"\x02\x06" + expand, b"No dynamic expansion for fooBar")
        check(b"!", "food fooBar fooBar!")
    with editor(doc, "Food FOOBAR fo", "(import (cf extensions)) (set-default! 'case-fold-search #f)") as (send, check):
        send(end + expand, b"No dynamic expansion for fo")
        check(b"", "Food FOOBAR fo")
    with editor(doc, "Food FOOBAR fo", "(import (cf extensions)) (set-default! 'dabbrev-case-replace #f)") as (send, check):
        check(end + expand, "Food FOOBAR FOOBAR")
    print("Case folding, spelling, duplicate removal, exhaustion, motion and undo passed")

    other = root / "peer.txt"
    other.write_text("food foobar foobar")
    with editor(doc, "food foobar fo", "(import (cf extensions)) (set-default! 'dabbrev-check-other-buffers #f)") as (send, check):
        send(end + expand, b"Expanded fo")
        send(open_file + b"peer.txt\r", b"Opened file")
        send(end + expand, b"No dynamic expansion for foobar")
        check(b"", other.read_text(), other)
        check(b"\x18\x1b[C", "food foobar foobar")
    other.write_text("uniqueWord")
    with editor(doc, "uni") as (send, check):
        send(open_file + b"peer.txt\r", b"Opened file")
        check(b"\x18\x1b[C" + end + expand, "uniqueWord")
    # Both bounded reads end in the middle of an identifier.
    long = "pre" + "x" * 262141
    with editor(doc, "a" + long[:-1] + " pre\n" + long + "y") as (send, check):
        send(b"\x05" + expand, b"No dynamic expansion for pre")
    print("Buffer identity, live siblings and clipped window edges passed")
