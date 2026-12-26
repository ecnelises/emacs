# SPDX-License-Identifier: GPL-3.0-or-later
"""Names can change independently of file paths and buffer contents."""
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, scheme

switch, close = b"\x18b", b"\x18k"
rename = b"\x1bxrename-buffer\r"
refresh = b"\x1bxuniquify-all-buffers\r"

with TemporaryDirectory() as tmp:
    root = Path(tmp)
    one, two, three = (root / d / "main.ml" for d in ("one/src", "two/src", "lib"))
    for path in one, two, three:
        path.parent.mkdir(parents=True)
    two.write_text("second")
    three.write_text("third")
    with editor(one, "first", companions=(two, three)) as (send, check):
        send(switch + b"main.ml<two/src>\r", b"2/3")
        check(b"!", "!second", two)
        send(rename + b"Pinned\r", b"Buffer renamed: Pinned")
        send(switch + b"main.ml<src>\r", b"1/3")
        send(switch + b"main.ml<lib>\r", b"3/3")
        send(close, b"Buffer closed")
        send(switch + b"Pinned\r", b"2/2")
        send(switch + b"main.ml\r", b"1/2")
        check(b"?", "?first")
        assert two.read_text() == "!second" and three.read_text() == "third"

    profile = """(import (only (cf extensions) set-default!))
(set-default! 'uniquify-buffer-name-style 'forward)"""
    with editor(one, "a", profile) as (send, check):
        send(b"\x18\x06" + bytes(two) + b"\r", b"2/2")
        send(switch + b"one/src/main.ml\r", b"1/2")
        init = (scheme / "init.scm").read_text()
        (one.parent / "test-init.scm").write_text(init + "\n" + profile.replace("'forward", "'post-forward"))
        send(b"\x03,R", b"Reloaded Scheme profile")
        send(switch + b"main.ml|two/src\r", b"2/2")
        new = root / "renamed.ml"
        send(b"\x18\x17" + bytes(new) + b"\r", b"Saved")
        send(refresh, b"Updated file buffer names")
        send(switch + b"main.ml\r", b"1/2")
        send(switch + b"renamed.ml\r", b"2/2")
        check(b"!", "!!second", new)
        assert one.read_text() == "a" and two.read_text() == "!second"

print("Uniquify names, pinned buffers, profile reload, close and Save As passed")
