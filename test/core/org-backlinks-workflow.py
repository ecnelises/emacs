# SPDX-License-Identifier: GPL-3.0-or-later
"""Backlinks must reflect the current agenda text and keep the source heading."""
import os
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, undo
from org_upstream import mx

exact = mx("org-occur-link-in-agenda-files")
todo = b"\x03\x14"
frame = b"\x1b[?25h"


def page(keys, count, *titles):
    data = send(keys, f"  {count} matches".encode()) + send(b"", frame)
    for title in titles:
        assert title.encode() in data, (title, data[-1000:])
    return data


with TemporaryDirectory(prefix="rev-backlinks-") as tmp:
    root = Path(tmp).resolve()
    notes = root / "org"
    notes.mkdir()
    path = root / "note.org"
    target = "* Design\n:PROPERTIES:\n:ID: stable\n:CUSTOM_ID: main\n:END:\n"
    source = notes / "links.org"
    text = ("#+CATEGORY: Notes\n"
            "* COMMENT Skip\n*** Child\n[[id:stable]]\n"
            "* Closed :ARCHIVE:\n** Old\n[[id:stable]]\n"
            "* Group :shared:\n*** Right\n中文 😀 [[id:stable][First]]\n[[id:stable]]\n"
            "*** Different\n[[id:absent][Other]]\n"
            "* Examples\n#+begin_src org\n[[id:stable]]\n#+end_src\n"
            "=id:stable= ~[[id:stable]]~\n# [[id:stable]]\n"
            "* Angle\n<id:stable>\n* Plain\nSee id:stable.\n").replace("\n", "\r\n")
    source.write_bytes(text.encode())
    with editor(path, target) as (send, check):
        page(exact, 3, "Right", "Angle", "Plain", "First")
        send(b"/shared\r", b"1 matches   / shared")
        # A same-size rewrite with the same modification time must invalidate
        # both the parsed outline and its link index, even after a stale edit.
        before = source.stat()
        other = text.replace("Right", "Wrong").replace("stable", "absent")
        other = other.replace("absent][Other", "stable][Other")
        source.write_bytes(other.encode())
        os.utime(source, ns=(before.st_atime_ns, before.st_mtime_ns))
        assert before.st_size == source.stat().st_size
        send(b"t", b"Result changed on disk")
        send(b"g", b"Different")
        check(b"\r" + todo, other.replace("*** Different", "*** TODO Different"), source)
        check(undo, other, source)
        # Without saving, make the target disappear from the live source.
        send(b"\x0e\x01# \x18\x06" + str(path).encode() + b"\r", b"Opened file")
        page(exact, 0)
        send(b"q", b"Cancelled")
        check(b"\x18\x06" + str(source).encode() + b"\r" + undo, other, source)
        assert path.read_text() == target
    print("Exact links, CRLF previews, duplicate hits, ancestors, stale disk and live source edits passed")
