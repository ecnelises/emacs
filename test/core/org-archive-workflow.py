# SPDX-License-Identifier: GPL-3.0-or-later
"""Compare archive placement/context and exercise cross-file revisions."""
from pathlib import Path
from tempfile import TemporaryDirectory
import os
import re

from editor_pty import editor, undo, save
from org_upstream import mx, upstream

archive, toggle, sibling = b"\x03$", b"\x03\x18a", b"\x03\x18A"
options = """(import (cf extensions))
(set-default! 'org-tags-column -38)
(set-default! 'org-archive-save-context-info '(olpath category todo itags))"""
search = b"\x13Alpha\r"


def cleaned(value):
    return re.sub(r"(:ARCHIVE_TIME: )[^\r\n]+", r"\1NOW", value)


def compare(command, keys, source, expected):
    with editor(doc, source, options) as (send, check):
        send(search + keys + save, b"Saved")
        actual = cleaned(doc.read_text())
        assert actual == expected, (command, repr(actual), repr(expected))
        check(undo, source)
    if "ORG_SOURCE" in os.environ:
        reference = upstream(root, source, """
        (require 'org-archive)
        (setq buffer-file-name (expand-file-name "notes.org"))
        (let ((org-tags-column -38) (org-archive-save-context-info '(olpath category todo itags)))
          (search-forward "Alpha") (%s) (princ (buffer-string)))""" % command)
        assert cleaned(reference) == expected, (command, repr(reference), repr(expected))


with TemporaryDirectory() as temp:
    root = Path(temp).resolve()
    doc = root / "notes.org"
    compare("org-toggle-archive-tag", toggle, "* Alpha :t:\nBody\n", "* Alpha                    :t:ARCHIVE:\nBody\n")
    compare("org-archive-to-archive-sibling", sibling,
            "* Parent\n** TODO Alpha\nBody\n*** Child\n** More\n* Next\n",
            "* Parent\n** More\n** Archive                   :ARCHIVE:\n*** TODO Alpha\n"
            ":PROPERTIES:\n:ARCHIVE_TIME: NOW\n:END:\nBody\n**** Child\n* Next\n")
    compare("org-archive-to-archive-sibling", sibling,
            "* Parent\n** Archive :ARCHIVE:\n*** Earlier\n** Alpha\n* Next\n",
            "* Parent\n** Archive :ARCHIVE:\n*** Earlier\n*** Alpha\n"
            ":PROPERTIES:\n:ARCHIVE_TIME: NOW\n:END:\n* Next\n")
    header = "#+ARCHIVE: ::* Archive\n#+FILETAGS: :a:\n* Parent :yes:\n"
    compare("org-archive-subtree", archive,
            header + "** DONE Alpha :me:\nCLOSED: [2025-02-13 Thu]\n*** Child\n** More\n* Next\n",
            header + "** More\n* Next\n\n* Archive\n\n** DONE Alpha               :a:yes:me:\n"
            "CLOSED: [2025-02-13 Thu]\n:PROPERTIES:\n:ARCHIVE_OLPATH: Parent\n:ARCHIVE_CATEGORY: notes\n"
            ":ARCHIVE_TODO: DONE\n:ARCHIVE_ITAGS: a yes\n:END:\n*** Child\n")
    header = "#+ARCHIVE: ::* Archive\n"
    entry = "** Alpha\n:PROPERTIES:\n:ARCHIVE_OLPATH: P\n:ARCHIVE_CATEGORY: notes\n:END:\n"
    compare("org-archive-subtree", b"\x03\x18\x13",
            header + "* P\n** Alpha\n* Q\n* Archive\n** old\n* End\n",
            header + "* P\n* Q\n* Archive\n** old\n\n" + entry + "* End\n")
    compare("org-archive-subtree-default", b"\x03\x18\x01",
            header + "* Archive\n** old\n* P\n** Alpha\n* Q\n",
            header + "* Archive\n** old\n\n" + entry + "* P\n* Q\n")
    header = "#+ARCHIVE: ::datetree/\n"
    compare("org-archive-subtree", archive,
            header + "* DONE Alpha\nCLOSED: [2024-05-31 Fri]\nBody\n* Next\n",
            header + "* Next\n* 2024\n** 2024-05 May\n*** 2024-05-31 Friday\n**** DONE Alpha\n"
            "CLOSED: [2024-05-31 Fri]\n:PROPERTIES:\n:ARCHIVE_CATEGORY: notes\n:ARCHIVE_TODO: DONE\n:END:\nBody\n")
    source = "* DONE Alpha\n*** Child\n* More\n"
    dest = root / "notes.org_archive"
    with editor(doc, source) as (send, check):
        send(archive + b"no\r", b"Cancelled")
        assert not dest.exists()
        send(archive, b"Type yes")
        dest.write_text("other writer")
        send(b"yes\r", b"file changed on disk")
        assert dest.read_text() == "other writer"
        dest.unlink()
        check(archive + b"yes\r", "* More\n")
        value = dest.read_text()
        assert f"Archived entries from file {doc}\n\n\n* DONE Alpha\n" in value, value
        assert ":ARCHIVE_TIME:" in value and ":ARCHIVE_TODO: DONE\n:END:\n*** Child\n" in value, value
    source = ("#+ARCHIVE: unused.org::\r\n* Group\r\n:PROPERTIES:\r\n:ARCHIVE: log.org::* Box\r\n"
              ":END:\r\n** DONE Alpha\r\n** TODO Beta\r\n")
    dest = root / "log.org"
    dest.write_bytes(b"* Box\r\n")
    with editor(doc, source, options) as (send, check):
        check(search + archive + b"yes\r", source.replace("** DONE Alpha\r\n", ""))
        assert dest.read_bytes() == (b"* Box\r\n\r\n** DONE Alpha\r\n:PROPERTIES:\r\n"
                                     b":ARCHIVE_OLPATH: Group\r\n:ARCHIVE_CATEGORY: notes\r\n"
                                     b":ARCHIVE_TODO: DONE\r\n:END:\r\n"), dest.read_bytes()
        assert not (root / "unused.org").exists()
    source = "* P\n** DONE A\n** TODO Live\n** DONE B\n*** TODO Unfinished\n** DONE C\n"
    with editor(doc, source, options) as (send, check):
        send(b"\x15" + toggle, b"Archive DONE A?")
        send(b"yes\r", b"Archive DONE C?")
        check(b"yes\r", source.replace("** DONE A", "** DONE A".ljust(29) + ":ARCHIVE:")
              .replace("** DONE C", "** DONE C".ljust(29) + ":ARCHIVE:"))
    source = "* Alpha\nBody\n* Out\n** Existing\n"
    with editor(doc, source) as (send, check):
        copied = source + "** Alpha\nBody\n"
        check(mx("org-refile-copy") + b"Out\r", copied)
        check(mx("org-refile-goto-last-stored") + b"!", source + "!** Alpha\nBody\n")
        check(undo + undo, source)
        check(mx("org-refile-reverse") + b"Out\r", "* Out\n** Alpha\nBody\n** Existing\n")
    source = "* Out\n** Existing\n* Alpha\nBody"
    with editor(doc, source) as (send, check):
        check(search + mx("org-refile-reverse") + b"Out\r", "* Out\n** Alpha\nBody\n** Existing")
    folder = root / "org"
    folder.mkdir()
    tasks = folder / "tasks.org"
    tasks.write_bytes(b"* Dest\r\n** Old\r\n")
    source = "* TODO Alpha\n** Nested\n* Next\n"
    with editor(doc, source) as (send, check):
        send(b"\x15" + mx("org-refile-copy") + b"Dest\r", b"Copied to")
        check(mx("org-refile-goto-last-stored") + b"!",
              "* Dest\r\n** Old\r\n!** TODO Alpha\r\n*** Nested\r\n", tasks)
        assert doc.read_text() == source

    # The live destination wins over disk. Both halves remain undoable.
    source = "#+ARCHIVE: org/tasks.org::* Dest\n* Alpha\n* Next\n"
    tasks.write_text("* Dest\n** Old\n")
    with editor(doc, source, options) as (send, check):
        send(b"\x18\x06org/tasks.org\r\x1b>** unsaved\r\x18bnotes.org\r" + search + archive + b"yes\r",
             b"Save both Org buffers")
        assert tasks.read_text() == "* Dest\n** Old\n"
        send(b"\x15\x18s", b"Saved 2 buffer")
        assert tasks.read_text() == ("* Dest\n** Old\n** unsaved\n\n** Alpha\n:PROPERTIES:\n"
                                     ":ARCHIVE_CATEGORY: notes\n:END:\n"), tasks.read_text()
        assert doc.read_text() == "#+ARCHIVE: org/tasks.org::* Dest\n* Next\n"
        send(undo + b"\x15\x18s", b"Saved 2 buffer")
        assert doc.read_text() == source and tasks.read_text() == "* Dest\n** Old\n** unsaved\n"
