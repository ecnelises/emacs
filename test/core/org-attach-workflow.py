# SPDX-License-Identifier: GPL-3.0-or-later
"""Attachment paths, guarded file operations and links in an isolated workspace."""
import os
from pathlib import Path
import re
from tempfile import TemporaryDirectory

from editor_pty import editor, save, undo
from org_upstream import mx, upstream

attach = b"\x03\x01"
options = "(import (cf extensions)) (set-default! 'org-tags-column -37)"
with TemporaryDirectory() as temp:
    root = Path(temp).resolve()
    doc = root / "project.org"
    photo = root / "图 one.png"
    photo.write_bytes(bytes(range(256)) * 1024)
    source = "* TODO Hi :tag:\nBody\n"
    with editor(doc, source, options) as (send, check):
        send(attach + b"c" + photo.name.encode() + b"\r", b"Attached 1 file")
        send(save, b"Saved")
        text = doc.read_text()
        match = re.search(r":ID:\s+([\da-f-]{36})", text)
        assert match and text.startswith("* TODO Hi                :tag:ATTACH:\n"), text
        identifier = match[1]
        folder = root / "data" / identifier[:2] / identifier[2:]
        copy = folder / photo.name
        assert copy.read_bytes() == photo.read_bytes()
        send(attach + b"c" + photo.name.encode() + b"\r", b"already exists")
        check(b"\x1b>" + mx("org-insert-last-stored-link"),
              text + f"[[attachment:{photo.name}][{photo.name}]]")
        check(undo, text)
        send(attach + b"dno\r", b"Cancelled")
        assert copy.is_file()
        send(attach + b"dyes\r" + save, b"Saved")
        assert ":ATTACH:" not in doc.read_text() and not copy.exists()
        assert next((folder / ".rev-trash").glob("*/*")).read_bytes() == photo.read_bytes()
    print("Attachment copy, ID, stored link, conflict and trash passed")
    sample = root / "sample.txt"
    sample.write_text("Hello attachment\n")
    directory = root / "notes"
    directory.mkdir()
    prop = ":PROPERTIES:\n:DIR: notes\n:END:\n"
    with editor(doc, "* Item\n" + prop + "See [[attachment:sample.txt][link]]\n", options) as (send, check):
        send(attach + b"asample.txt\r" + save, b"Saved")
        assert (directory / "sample.txt").read_text() == sample.read_text()
        send(b"\x13link\r\x03\x0f", b"Opened attachment")
        check(b"!", "!Hello attachment\n", directory / "sample.txt")
        assert sample.read_text() == "Hello attachment\n"
    with editor(doc, "* Item\n" + prop, options) as (send, check):
        send(attach + b"z" + save, b"Saved")
        assert ":ATTACH:" in doc.read_text()
        send(attach + b"O", b"Opened attachment")
        check(b"", "!Hello attachment\n", directory / "sample.txt")
    with editor(doc, "* Item\n" + prop, options) as (send, check):
        send(attach + b"F", b"Dired   ~/notes")
        send(b"q" + attach + b"nreadme.txt\r", b"Attached 1 file")
        check("中文\r".encode(), "中文\n", directory / "readme.txt")
        send(b"\x15\x18s", b"Saved 1 buffer")
    for op, method in ((b"l", "hard"), (b"y", "symbolic"), (b"m", "move")):
        file = root / f"{method}.bin"
        file.write_bytes(b"\x00\xff\n" * 8)
        target = directory / file.name
        with editor(doc, "* Item\n" + prop, options) as (send, check):
            send(attach + op + file.name.encode() + b"\r" + (b"" if op == b"y" else b"yes\r"), b"Attached 1 file")
            send(save, b"Saved")
            assert target.read_bytes() == b"\x00\xff\n" * 8
            assert target.is_symlink() == (method == "symbolic")
            assert file.exists() == (method != "move")
            if method == "hard":
                assert target.stat().st_ino == file.stat().st_ino
    with editor(doc, doc.read_text(), options) as (send, check):
        send(attach + b"Dyes\r" + save, b"Saved")
        assert set(p.name for p in directory.iterdir()) == {".rev-trash"}
        assert (root / "hard.bin").is_file() and (root / "symbolic.bin").is_file()
        assert doc.read_text() == "* Item\n" + prop
    relative = options + " (set-default! 'org-attach-dir-relative #t)"
    with editor(doc, "* Item\n", relative) as (send, check):
        send(attach + b"snotes\r" + save, b"Saved")
        assert ":DIR:      notes" in doc.read_text(), doc.read_text()
        check(attach + b"S", "* Item\n")
    with editor(doc, "* Item\n" + prop, options) as (send, check):
        send(attach + b"bproject.org\r" + save, b"Saved")
        assert (directory / doc.name).read_text() == "* Item\n" + prop
    inputs = root / "items"
    inputs.mkdir()
    for name in ("alpha", "beta"):
        (inputs / name).write_text("in " + name)
    with editor(doc, "* Item\n" + prop, options) as (send, check):
        send(b"\x18ditems\r*", b"2 visible marked")
        send(mx("org-attach-dired-to-subtree") + b"yes\r", b"Attached 2 file")
        send(save, b"Saved")
        for name in ("alpha", "beta"):
            assert (directory / name).read_text() == "in " + name
    print("Attachment open, Dired, new, links, move, delete, DIR and buffer passed")
    with editor(doc, "* Item\n" + prop, options) as (send, check):
        send(attach + b"n../escape\r", b"Expected one attachment name")
        send(attach + b"uhttp://localhost/x\r", b"Expected an HTTPS URL")
        send(attach + b"uhttps://example.org/thing\rfile.bin\rno\r", b"Download cancelled")
        send(b"\x18\x11" + attach + b"csample.txt\r", b"read-only")
        assert not (directory / "sample.txt").exists()
    racefile = root / "race.txt"
    racefile.write_bytes(b"old")
    with editor(doc, "* Item\n" + prop, options) as (send, check):
        send(attach + b"mrace.txt\r", b"rename 1 file")
        racefile.write_bytes(b"edited")
        send(b"yes\r", b"Source file changed")
        assert racefile.read_bytes() == b"edited" and not (directory / "race.txt").exists()
        check(b"", "* Item\n" + prop)
    with editor(doc, "* Danger\n:PROPERTIES:\n:ID: ../../escape\n:END:\n") as (send, check):
        send(attach + b"c", b"Invalid attachment ID")
    (root / "alias").symlink_to(directory, target_is_directory=True)
    with editor(doc, "* Danger\n:PROPERTIES:\n:DIR: alias\n:END:\n") as (send, check):
        send(attach + b"csample.txt\r", b"contains a link")
        assert not (directory / "sample.txt").exists()
    inherited = "* Parent\n" + prop + "** Child\n"
    with editor(doc, inherited, options + " (set-default! 'org-attach-use-inheritance #t)") as (send, check):
        send(b"\x13Child\r" + attach + b"csample.txt\r" + save, b"Saved")
        assert (directory / "sample.txt").read_text() == sample.read_text()
        assert ":ID:" not in doc.read_text() and ":ATTACH:" in doc.read_text().split("** Child")[1]
    with editor(doc, "* Item\n" + prop, options) as (send, check):
        for name in ("charlie", "delta"):
            (inputs / name).write_text(name)
        send(b"\x18ditems\r*", b"4 visible marked")
        send(mx("org-attach-dired-to-subtree"), b"already exists")
        assert not (directory / "charlie").exists() and not (directory / "delta").exists()
        send(b"q", b"Item")
    print("Changed, read-only, symlink, traversal, partial and duplicate writes refused")
    if "ORG_SOURCE" in os.environ:
        for n, value in enumerate(("* TODO Alpha :tag:\nBody\n",
                                   "* TODO Alpha\n:PROPERTIES:\n:ID: abc-123\n:END:\n",
                                   "* Alpha\n:PROPERTIES:\n:DIR: user\n:END:\n")):
            def normalize(s):
                return re.sub(r"(:ID: +)[-\da-fA-F]{36}", r"\1UUID", s)

            upstream_dir = root / f"gnu-{n}"
            upstream_dir.mkdir()
            (upstream_dir / "sample.txt").write_text(sample.read_text())
            reference = upstream(upstream_dir, value, """
                (require 'org-attach)
                (setq buffer-file-name (expand-file-name "doc.org"))
                (let ((org-tags-column -37) (org-id-track-globally nil))
                  (org-attach-attach (expand-file-name "sample.txt") nil 'cp)
                  (princ (buffer-string)))""")
            with editor(doc, value, options) as (send, check):
                send(attach + b"csample.txt\r" + save, b"Saved")
                assert normalize(doc.read_text()) == normalize(reference), (doc.read_text(), reference)
        print("Three GNU attachment metadata fixtures matched")
