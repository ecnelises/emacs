# SPDX-License-Identifier: GPL-3.0-or-later
"""Follow a captured task and its ID across files and editor restarts."""
import json
from pathlib import Path
import re
from tempfile import TemporaryDirectory

from editor_pty import editor, save, undo
from org_upstream import mx


def locations():
    rows = [tuple(row) for row in json.loads(index.read_text())]
    assert len(rows) == len(set(rows)), rows
    return set(rows)


follow, archive, save_all = b"\x03\x0f", b"\x03$", b"\x15\x18s"
rebuild = mx("org-id-update-id-locations")

with TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    state = dict(CHEZ_EDITOR_STATE=str(root / "state"))
    index = root / "state/org-ids/data"
    inbox = root / "inbox.org"
    links = root / "links.org"
    work = root / "org/work.org"
    history = root / "org/work.org_archive"
    work.parent.mkdir()
    original = b"#+STARTUP: odd\r\n* Projects\r\n"
    work.write_bytes(original)
    with editor(inbox, "* Incoming\n", **state) as (send, check):
        send(b"\x03ct", b"C-c C-c finish")
        send("Finish 样本".encode() + b"\x03\x03\x1b<\x13Finish\r" +
             mx("org-id-get-create") + save, b"Saved")
        key = re.search(r":ID: (\S+)", inbox.read_text())[1]
        send(b"\x15\x03\x17Projects\r", b"Refiled to")
        assert (key, str(work)) in locations()
        send(b"\x03at", b"Open tasks   1 matches")
        send(b"I", b"Clock started")
        send(b"O", b"Clock stopped")
        send(b"s", b"Saved 2 buffers")
        task = work.read_bytes()
        assert task.startswith(original + "*** TODO Finish 样本\r\n".encode()), task
        assert b"\n" not in task.replace(b"\r\n", b"")
        clock = re.search(rb"CLOCK: \[[^\]]+\]--\[[^\]]+\] => +\d+:\d+\r\n", task)[0]
        send(b"$yes\r", b"Subtree archived")
        send(b"s", b"Saved 1 buffer")
        assert (key, str(history)) in locations()
        assert inbox.read_text() == "* Incoming\n" and work.read_bytes() == original
        stored = history.read_bytes()
        for token in (clock, key.encode(), b":ARCHIVE_OLPATH: Projects\r\n", "Finish 样本".encode()):
            assert stored.count(token) == 1, stored

    # A full rebuild must keep valid archive hints and drop stale paths,
    # even if a previous parent directory disappeared between sessions.
    index.write_text(json.dumps([*locations(), (key, str(root / "gone/old.org"))]))
    with editor(links, f"[[id:{key}][Task]]\n", **state) as (send, check):
        send(rebuild, b"Indexed 1 Org IDs")
        assert locations() == {(key, str(history))}
        check(follow + b"!", stored.decode().replace("* TODO Finish", "!* TODO Finish"), history)
        check(undo, stored.decode(), history)

    # Simulate an interruption after the archive write, before the source
    # save. A changed timestamp must not make retrying duplicate the task.
    older = stored.replace(b":ARCHIVE_TIME: ", b":ARCHIVE_TIME: old ")
    history.write_bytes(older)
    with editor(work, task.decode(), **state) as (send, check):
        send(b"\x13Finish\r" + archive, b"Duplicate Org ID")
        assert history.read_bytes() == older
        check(b"", task.decode())

with TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    state = dict(CHEZ_EDITOR_STATE=str(root / "state"))
    index = root / "state/org-ids/data"
    src, dest = root / "inbox.org", root / "old.org"
    raw = ("#+ARCHIVE: old.org::* Archive\n* Main\n** Sub\n:PROPERTIES:\n:ID: child\n:END:\n"
           "#+begin_example\n** Literal\n:PROPERTIES:\n:ID: ignored\n:END:\n#+end_example\n")
    dest.write_text("* Archive\n")
    with editor(src, raw, **state) as (send, check):
        send(b"\x18\x06old.org\r\x18binbox.org\r\x13Main\r" + archive + b"no\r", b"Cancelled")
        assert not index.exists()
        send(archive + b"yes\r", b"Save both Org buffers")
        assert locations() == {("child", str(dest))}
        send(undo + rebuild, b"Indexed 1 Org IDs")
        assert locations() == {("child", str(src))}
        send(b"\x1b<\x13Main\r" + archive + b"yes\r" + save_all, b"Saved 2 buffers")
    with editor(root / "links.org", "[[id:child]]\n", **state) as (send, check):
        old = dest.read_text()
        assert "*** Sub\n" in old
        check(follow + b"!", old.replace("*** Sub\n", "!*** Sub\n"), dest)
        check(undo, old, dest)
    # A collision on a child also protects its parent.
    with editor(src, raw, **state) as (send, check):
        send(b"\x13Main\r" + archive, b"Duplicate Org ID child")
        check(b"", raw)
        assert dest.read_text() == old

print("Org capture, refile, agenda clock, archive, undo, retry and persistent ID links passed")
