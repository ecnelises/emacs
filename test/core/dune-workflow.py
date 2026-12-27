# SPDX-License-Identifier: GPL-3.0-or-later
"""Edit Dune stanzas and inspect project defaults without a toolchain."""
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import cancel, editor, undo


with TemporaryDirectory() as tmp:
    root = Path(tmp)
    (root / "dune-project").write_text("(lang dune 3.0)\n")
    source = "(library\r\n(name test_one)\r\n(public_name demo.util))\r\n"
    formatted = source.replace("\n(", "\n (")
    with editor(root / "dune", source) as (send, check):
        send(b"\x03li", b"Scheme dune   2 definitions")
        check(b"\x18h\x1b\x1c", formatted)
        check(undo, source)
        check(b"\x1bgidemo.util\ra", source.replace("demo.util", "ademo.util"))
        check(undo, source)
        send(b"\x03\x0b", b"[dune build]")
        send(cancel + b"\x03\x14", b"[dune runtest]")
        send(cancel, b"cancelled")
    profile = """(editor-formatter! 'dune "/usr/bin/sed" "s/^(/ (/")"""
    with editor(root / "dune.inc", "(library)\n", profile) as (send, check):
        send(b"\x03\x06", b"Formatted with")
        check(b"", " (library)\n")
        check(undo, "(library)\n")
    with editor(root / "dune-workspace", "(toolcha") as (send, check):
        send(b"\x05\x03l\t", b"Completed")
        check(b"", "(toolchain")
