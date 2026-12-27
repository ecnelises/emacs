# SPDX-License-Identifier: GPL-3.0-or-later
"""Fold parsed document sections through the terminal's real keymap."""
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, undo, cancel, save


def mx(name):
    return b"\x1bx" + name.encode() + b"\r"


next_heading, previous = b"\x03\x0e", b"\x03\x10"
global_cycle, show_all = b"\x1b[Z", b"\x03\x01"
with TemporaryDirectory() as tmp:
    root = Path(tmp)
    for suffix, title, child, grandchild, literal, peer in [
        ("md", "Intro\r\n=====", "## Child ##", "### Deep", "~~~\r\n# False\r\n~~~", "# Peer"),
        ("scrbl", "@section{Intro\r\nGuide}", "@subsection{Child}", "@subsubsection{Deep}",
         "@verbatim|{\r\n@section{False}\r\n}|", "@section{Peer}"),
    ]:
        path = root / ("指南." + suffix)
        source = "\r\n".join([title, "parent body", child, "hidden text", grandchild, "* needle",
                              literal, peer, "last body"])
        with editor(path, source) as (send, check):
            hidden = send(b"\t", b"Subtree folded")
            assert "…".encode() in hidden and b"Peer" in hidden and b"Child" not in hidden
            assert (b"=====" if suffix == "md" else b"Guide") in hidden
            children = send(b"\t", b"Showing children")
            assert b"Child" in children and b"parent body" in children and b"hidden text" not in children
            assert b"needle" in send(b"\t", b"Subtree expanded")
            top = send(global_cycle, b"Top-level headings")
            assert b"Child" not in top and b"Peer" in top
            all_heads = send(global_cycle, b"All headings")
            assert b"Child" in all_heads and b"Deep" in all_heads and b"False" not in all_heads
            assert b"last body" in send(global_cycle, b"All text visible")
            send(mx("outline-hide-subtree"), b"Subtree folded")
            send(mx("outline-show-children"), b"Showing children")
            send(mx("outline-show-subtree"), b"Subtree expanded")
            send(mx("outline-hide-body"), b"All headings")
            send(show_all, b"All text visible")
            send(b"\t", b"Subtree folded")
            check(next_heading + b"!", source.replace(peer, "!" + peer))
            check(undo, source)
            send(b"\x1b<" + show_all, b"All text visible")
            send(b"\t", b"Subtree folded")
            check(next_heading + previous + b"!", "!" + source)
            check(undo, source)
        with editor(path, source) as (send, check):
            send(b"\t", b"Subtree folded")
            matched = send(b"\x13needle\n", b"Match 1/1")
            assert b"\x1b[7mneedle" in matched
            send(cancel + show_all, b"All text visible")
            send(save, b"Saved")
            assert path.read_bytes() == source.encode()
        with editor(path, source) as (send, check):
            send(b"\t", b"Subtree folded")
            send(b"\x13needle\x07", b"Cancelled")
            # Search cancellation must restore the fold. Delete at its
            # left edge reveals the hidden entry before editing it.
            send(b"\x0e\x05\x04", b"Revealed folded text")
            send(save, b"Saved")
            assert path.read_bytes() == source.encode()
        with editor(path, source) as (send, check):
            send(b"\t", b"Subtree folded")
            check(b"\x0e\x0e!", source.replace(peer, "!" + peer))
    # Independent subtrees and the Setext underline keep their own EOL.
    source = "Start\n-----\ntext\n## Next\ninside\n## End\n"
    with editor(root / "notes.md", source) as (send, check):
        send(b"\x0e\t", b"Subtree folded")
        both = send(next_heading + b"\t", b"Subtree folded")
        assert b"inside" not in both and b"text" not in both
        shown = send(previous + b"\t", b"Subtree expanded")
        assert b"text" in shown and b"inside" not in shown
        check(b"\x152" + next_heading + b"!", source.replace("## End", "!## End"))
