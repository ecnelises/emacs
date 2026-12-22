# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise clocks, dynamic blocks and real editing history via the terminal."""
from datetime import datetime, timedelta
from difflib import unified_diff
import os
from pathlib import Path
import re
from tempfile import TemporaryDirectory

from editor_pty import editor, save, undo
from org_upstream import mx, upstream


def clean(text):
    return re.sub(r"Clock summary at \[[^\]]+\]", "Clock summary at [NOW]", text)


log = """* TODO Project :work:
:PROPERTIES:
:Effort:   1:00
:END:
:LOGBOOK:
CLOCK: [2026-11-14 Sat 10:30]--[2026-11-14 Sat 11:30] =>  1:00
:END:
** DONE Sub :tag:
CLOCK: [2026-11-14 Sat 12:00]--[2026-11-14 Sat 14:30] =>  2:30
*** Deep
CLOCK: [2026-11-14 Sat 16:00]--[2026-11-14 Sat 16:30] =>  0:30
* Another
CLOCK: [2026-11-15 Sun 15:00]--[2026-11-15 Sun 15:30] =>  0:30
* Empty
"""
params = (
    ":maxlevel 2", ":maxlevel 3 :compact t", ":maxlevel 3 :link t :tags t :todo t",
    ":block 2026-11-14", ':maxlevel 1 :formula % :properties ("Effort")',
    ':maxlevel 2 :match "tag"', ":block 2025 :noheader t", ":block 2026-W46 :indent nil",
    ":maxlevel 3 :block 2026-Q4 :link t :emphasize t", ":maxlevel 3 :block 2026-11-15 :formula %",
    ':maxlevel 2 :tstart "2026-11-14 11:00" :tend "2026-11-14 13:00" :tags t :timestamp t',
    ':level t :tags t :timestamp t :properties ("Effort") :tcolumns 1',
    ":block 2026-11 :formula %", ":block 2026-11 :step day :stepskip0 t",
)
block = "#+BEGIN: clocktable :scope file {}\nOld\n#+END:\n"
expected = """#+BEGIN: clocktable :scope file :maxlevel 2
#+CAPTION: Clock summary at [NOW]
| Headline     |   Time |      |
|--------------+--------+------|
| *Total time* | *4:30* |      |
|--------------+--------+------|
| Project      |   4:00 |      |
| \\_  Sub      |        | 3:00 |
| Another      |   0:30 |      |
#+END:
"""
prefix = b"\x03\x18"
update = prefix + b"\x15"
ctrlcc = b"\x03\x03"
with TemporaryDirectory() as temp:
    root = Path(temp).resolve()
    doc = root / "clocks.org"
    original = "".join(block.format(p) for p in params) + log
    with editor(doc, original) as (send, check):
        send(b"\x15" + update, f"Updated {len(params)} dynamic blocks".encode())
        send(save, b"Saved")
        actual = clean(doc.read_text())
        assert actual.startswith(expected), actual[:500]
        assert "1:30" in actual and "88.9" in actual and "3:00" in actual and "Old" not in actual
        check(undo, original)
        send(ctrlcc + save, b"Saved")
        assert clean(doc.read_text()) == expected + original[len(block.format(params[0])):]
    if "ORG_SOURCE" in os.environ:
        reference = clean(upstream(root, original, "(require 'org-clock) (org-update-all-dblocks) (princ (buffer-string))"))
        assert reference == actual, "\n".join(unified_diff(reference.splitlines(), actual.splitlines()))
    print(f"{len(params)} clocktables checked")
    overnight = ("* TODO Night :late:\n:LOGBOOK:\n"
                 "CLOCK: [2026-11-14 Sat 23:30]--[2026-11-15 Sun 00:45] =>  1:15\n:END:\n")
    with editor(doc, overnight) as (send, check):
        send(mx("org-clock-report") + save, b"Saved")
        generated = clean(doc.read_text())
        assert "clocktable :scope subtree :maxlevel 2" in generated and "*1:15*" in generated
        check(undo, overnight)
        send(b"\x15\x15" + prefix + b"\x042026-11-14\r2026-11-15\r", b"Clocked 0:30")
        send(mx("org-clock-remove-overlays"), b"Clock totals hidden")
        send(b"\x15\x15" + prefix + b"\x042026-11-15\r2026-11-16\r", b"Clocked 0:45")
        check(mx("org-clock-remove-overlays"), overnight)
    reports = ("  #+BEGIN: clocktable :block 2026-11-15\n  previous\n  #+END:\n" + overnight).replace("\n", "\r\n")
    with editor(doc, reports) as (send, check):
        send(b"\x0e" + update + save, b"Saved")
        data = doc.read_bytes()
        assert b"\r\n  #+CAPTION:" in data and b"*0:45*" in data and b"\n" not in data.replace(b"\r\n", b"")
        check(undo, reports)
    broken = block.format(params[0]) + "#+begin: arbitrary\nprecious\n#+end:\n" + log
    with editor(doc, broken) as (send, check):
        send(mx("org-update-all-dblocks"), b"Unsupported dynamic block")
        check(b"", broken)
    now = datetime.now()
    then = now - timedelta(hours=2)
    current = f"* Task\nCLOCK: [{then:%Y-%m-%d %a %H:%M}]\n"
    with editor(doc, current + "* Other\nCLOCK: [2021-01-01 Fri 00:00]\n") as (send, check):
        send(prefix + b"\x0f", b"Multiple active clocks")
        send(prefix + b"\x1aTask\rm1:00\r" + save, b"Saved")
        text = doc.read_text()
        assert text.count(" =>  1:00") == 1 and "Other\nCLOCK: [2021" in text, text
        check(prefix + b"\x11", text.split("* Other")[0] + "* Other\n")
    start, stop, cancel = prefix + b"\t", prefix + b"\x0f", prefix + b"\x11"
    with editor(doc, "* One\n* Two\n") as (send, check):
        send(start, b"Clock started")
        send(b"\x13Two\r" + start + save, b"Saved")
        switched = doc.read_text()
        assert switched.count("CLOCK:") == 2 and switched.count(" => ") == 1
        send(undo + save, b"Saved")
        assert doc.read_text().count("CLOCK:") == 1 and " => " not in doc.read_text()
        check(cancel, "* One\n* Two\n")
    with editor(doc, "* One\n") as (send, check):
        peer = root / "other.org"
        peer.write_text("* Two\n")
        send(start, b"Clock started")
        send(b"\x18\x06other.org\r" + start + b"\x15\x18s", b"Saved 2 buffers")
        assert " => " in doc.read_text() and "CLOCK:" in peer.read_text()
        send(undo + b"\x15\x18s", b"Saved 2 buffers")
        assert " => " not in doc.read_text() and peer.read_text() == "* Two\n"
        send(stop, b"Clock stopped")
        send(prefix + b"\x18", b"Clock started")
        send(mx("org-clock-modify-effort-estimate") + b"1:30\r", b"Effort is now 1:30")
        send(cancel + b"\x15\x18s", b"Saved 1 buffer")
        assert doc.read_text().count("CLOCK:") == 1 and ":Effort:   1:30" in doc.read_text()
        assert peer.read_text() == "* Two\n"
    with editor(doc, "* Idle\n", "(import (cf extensions)) (set-default! 'org-clock-auto-clockout-timer 1)") as (send, check):
        send(start, b"Clock started")
        send(b"", b"Clock stopped after idle timeout")
        send(save, b"Saved")
        assert " => " in doc.read_text()
    with editor(doc, "#+PROPERTY: Effort_ALL 0:15 0:30 1:00\n* Alpha\n") as (send, check):
        send(b"\x0e" + prefix + b"e0:30\r", b"Effort is now 0:30")
        send(prefix + b"E" + save, b"Saved")
        assert ":Effort:   1:00" in doc.read_text(), doc.read_text()
        send(prefix + b"E", b"No next allowed effort")
    with editor(doc, "* Task\n") as (send, check):
        send(mx("org-clock-mark-default-task"), b"Default clock task")
        send(b"\x15" + start + b"\r", b"Clock started")
        check(cancel, "* Task\n")
    stamp = "* T\nCLOCK: [2026-11-14 Sat 10:32]--[2026-11-14 Sat 11:32] =>  3:00\n"
    with editor(doc, stamp) as (send, check):
        check(b"\x13" + b"10:\r" + ctrlcc, stamp.replace("3:00", "1:00"))
        check(mx("org-clock-timestamps-up"), stamp.replace("3:00", "1:00").replace(":32]", ":35]"))
        check(mx("org-clock-timestamps-down"), stamp.replace("3:00", "1:00").replace(":32]", ":30]"))
    if "ORG_SOURCE" in os.environ:
        result = upstream(root, stamp, """
          (require 'org-clock) (search-forward "10:") (org-clock-update-time-maybe)
          (org-clock-timestamps-up) (princ (buffer-string))
          (org-clock-timestamps-down) (princ (buffer-string))""")
        assert result == "".join(stamp.replace("3:00", "1:00").replace(":32]", value) for value in (":35]", ":30]"))
    with editor(doc, "* T\nCLOCK: [2026-11-14 Sat 10:32]--[2026-11-14 Sat 11:32] keep me\n") as (send, check):
        send(b"\x0e" + ctrlcc, b"Unexpected text after clock")
    with editor(doc, "* Read only\n") as (send, check):
        peer.write_text("* Target\n")
        send(start + b"\x18\x11\x18\x06other.org\r" + start, b"read-only")
        send(prefix + b"\n", b"Running clock")
        check(b"\x18\x11" + cancel, "* Read only\n")
        assert peer.read_text() == "* Target\n"
    with editor(doc, "* Alpha\n" + block.format(":block 2026-11-14").replace("file", "agenda") + overnight,
                "(import (cf extensions)) (set-default! 'org-agenda-files '(\"other.org\"))") as (send, check):
        peer.write_text(log)
        send(b"\x0e" + update + save, b"Saved")
        actual = doc.read_text()
        assert "*4:30*" in actual and "other.org" in actual and "*File time*" in actual, actual
    print("Clock editing, idle timeout, totals, resolution, peer history and undo passed")
