# SPDX-License-Identifier: GPL-3.0-or-later
"""Calendar navigation and direct task edits in the built-in agenda."""
from datetime import date, timedelta
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, save, undo, cancel

agenda, mx = b"\x03a", b"\x1bx"
now = date.today()


def day(n):
    return (now + timedelta(days=n)).isoformat()


def stamp(n, options=""):
    return f"<{day(n)}{options}>"


with TemporaryDirectory() as tmp:
    root = Path(tmp)
    path = root / "live.org"
    folder = root / "org"
    folder.mkdir()
    other = folder / "team.org"
    original = (f"* TODO [#A] Late\nDEADLINE: {stamp(-3)}\n"
                f"* Coffee {stamp(0, ' 15:30')}\nMeet at {stamp(0, ' 09:00')}\n"
                f"* Festival {stamp(0)}--{stamp(1)}\n"
                f"* TODO Soon\nDEADLINE: {stamp(3)}\n"
                f"* TODO Standup\nSCHEDULED: {stamp(-14, ' 10:00 +1w')}\n"
                f"* DONE Done {stamp(0)}\n* COMMENT Ignore {stamp(0)}\n"
                f"* Archive :ARCHIVE:\n** TODO Old {stamp(0)}\n"
                f"* Notes\n#+begin_src\n* TODO Hidden {stamp(0)}\n#+end_src\n")
    # Put the body on a different row from the agenda preview. With Org
    # indentation both have four spaces and the terminal can reuse the row.
    data = ("#+TODO: NEXT(n) WAITING(w) | DONE(d) CANCELLED(c)\n#+FILETAGS: :team:\n"
            "* Project :work:\n** NEXT Release\n\nunique paragraph\n** CANCELLED Skip\n")
    other.write_text(data)
    # Near month end the selected entry may scroll the Month heading
    # above a 20-row viewport. Keep the whole calendar in this fixture.
    with editor(path, original, size=(52, 132)) as (send, check):
        send(b"\x03Wa", b"Agenda  [a]")
        send(b"t", b"Open tasks   4 matches")
        send(b"q\x03Wo", b"Open TODOs")
        send(cancel + b"q", b"Cancelled")
        send(agenda + b"a", b"Week   9 matches")
        send(b"", b"Overdue 3d")
        send(b"", b"09:00  Event")
        send(b"", b"10:00  Scheduled")
        send(b"", b"15:30  Event")
        send(b"", b"Due in 3d")
        send(b"vd", b"Day   7 matches")
        send(b"f", b"Day   1 matches")
        send(b"b", b"Day   7 matches")
        send(b"vm", b"Month")
        send(b"w", b"Week   9 matches")
        send(b"j", b"Agenda date")
        send(b"+3\r", day(3).encode())
        send(b".", b"Week   9 matches")
        send(b"vt", b"Open tasks   4 matches")
        send(b"/standup\r", b"1 matches   / standup")
        send(b"t", b"Repeated TODO")
        send(b"q" + save, b"Saved")
        assert f"<{day(-7)} {now:%a} 10:00 +1w>" in path.read_text(), path.read_text()
        check(undo, original)
        send(mx + b"org-agenda\r", b"Agenda  [a]")
        send(b"m", b"Tags (+work")
        send(b"+work+team/NEXT\r", b"NEXT Release")
        # This unopened file changed after rendering. No stale source edit.
        other.write_text(data.replace("Release", "Publish"))
        send(b"t", b"Result changed on disk")
        send(b"g", b"NEXT Publish")
        send(b"tw", b"WAITING   C-x C-s")
        send(b"q" + save, b"Saved")
        assert other.read_text() == data.replace("NEXT Release", "WAITING Publish")
        send(agenda + b"/[unterminated\r", b"Invalid regular expression")
        send(agenda + b"/^unique [a-z]+$\r", b"1 matches")
        send(b"", b"unique paragraph")
        send(b"q", b"Cancelled")
        send(agenda + b"sunique paragraph\r", b"WAITING Publish")
        send(b",A\r", b"Priority updated")
        send(b"\x03\x13+1 13:30\r", b"SCHEDULED: updated")
        send(b"\x03\x04+2\r", b"DEADLINE: updated")
        send(b":ship:dev\r", b"Tags updated")
        send(b"\r" + save, b"Saved")
        revised = other.read_text()
        assert "** WAITING [#A] Publish" in revised and ":ship:dev:" in revised
        assert day(1) in revised and "13:30" in revised and day(2) in revised
        send(agenda + b"d", b"Completed   2 matches")
        send(b"q" + agenda + b"u", b"No matching entries")
        send(b"q", b"Cancelled")
    with editor(path, "* TODO Live") as (send, check):
        send(b"\x05 edit" + agenda + b"t", b"Live edit")
        send(b"/live edit\r", b"1 matches")
        send(b"t", b"DONE   C-x C-s")
        check(b"q", "* DONE Live edit")
        check(undo, "* TODO Live edit")
    # Refile child headings with their body. A stale target must never
    # remove the source. The completed transfer has a single undo frame.
    refile = root / "moves"
    (refile / "org").mkdir(parents=True)
    inbox, target = refile / "inbox.org", refile / "org" / "work.org"
    tree = "* TODO Plan\n** Details\nbody\n* Group\n"
    dest = "* Work\r\n** Next\r\n* Later"
    target.write_bytes(dest.encode())
    with editor(inbox, tree) as (send, check):
        send(agenda + b"t\x03\x17group\r", b"Subtree updated")
        check(b"q", "* Group\n** TODO Plan\n*** Details\nbody\n")
        check(undo, tree)
        send(agenda + b"tW", b"Refile to")
        target.write_bytes((dest + "!").encode())
        send(b"next\r", b"Result changed on disk")
        check(b"q", tree)
        send(agenda + b"tWnext\r", b"Refiled to")
        assert inbox.read_bytes() == tree.encode() and target.read_bytes() == (dest + "!").encode()
        send(b"s", b"Saved 2 buffer")
        assert inbox.read_text() == "* Group\n"
        assert target.read_bytes() == b"* Work\r\n** Next\r\n*** TODO Plan\r\n**** Details\r\nbody\r\n* Later!"
        send(b"q" + undo + b"\x15\x18s", b"Saved 2 buffers")
        assert inbox.read_text() == tree and target.read_bytes() == (dest + "!").encode()
        send(b"\x1b<\x15\x03\x17top level\r", b"Refiled to")
        send(b"\x15\x18s", b"Saved 2 buffers")
        assert inbox.read_text() == "* Group\n"
        assert target.read_bytes() == (dest + "!\r\n* TODO Plan\r\n** Details\r\nbody\r\n").encode()
    focus = ("#+CATEGORY: Inbox\n* Projects :work:\n:PROPERTIES:\n:CATEGORY: Team\n:END:\n"
             "** Active\n*** TODO [#A] Design\nDEADLINE: " + stamp(4) + "\n"
             ":PROPERTIES:\n:OWNER: Ada Lovelace\n:END:\n"
             "** Dormant\n*** DONE Old\n*** TODO COMMENT Omitted\n**** TODO Hidden\n"
             "* TODO Routine\n")
    (root / "focus").mkdir()
    with editor(root / "focus" / "live.org", focus) as (send, check):
        send(agenda + b"n", b"Agenda and tasks   4 matches")
        send(b"", b"Open tasks")
        send(b"", b"Routine")
        send(b"q" + agenda + b"#", b"Stuck projects   1 matches")
        send(b"", b"Dormant")
        send(b"q" + agenda + b'M+work+LEVEL=3+OWNER="Ada Lovelace"+PRIORITY="A"\r', b"Design")
        send(b"", b"Team")
        send(b'q' + agenda + b'mCATEGORY="Team"+DEADLINE<="<+7d>"\r', b"1 matches")
        send(b"\r", b"live.org")
        check(b"\x05!", focus.replace("Design", "Design!"))
    scope = root / "scope"
    (scope / "org").mkdir(parents=True)
    (scope / "org" / "other.org").write_text("* TODO Elsewhere\n")
    topics = "* Group :focus:\n** TODO Parent\n*** TODO Child\n** TODO Sibling\n"
    with editor(scope / "locked.org", topics) as (send, check):
        send(agenda + b"<t", b"Open tasks   3 matches   Restricted to file")
        send(b"q" + agenda + b"t", b"Open tasks   4 matches")
        send(b"q\x0e" + agenda + b"<<Mfocus\r", b"2 matches   Restricted to subtree")
        send(b"q\x00\x0e" + agenda + b"<<t", b"1 matches   Restricted to region")
        send(b"q" + cancel + b"\x1b<\x0e\x03\x18<", b"Agenda restricted to subtree")
        send(agenda + b"t", b"2 matches   Restricted to subtree")
        # The action itself refreshes the agenda. A second refresh
        # leaves the header unchanged, so the TTY won't repaint it.
        paint = send(b"t", b"DONE   C-x C-s")
        assert b"1 matches   Restricted to subtree" in paint, paint[-600:]
        send(b"gq" + agenda + b"t", b"1 matches   Restricted to subtree")
        send(b"q\x1b<!" + agenda + b"t", b"Restriction changed")
        send(b"\x03\x18>", b"Agenda restriction cleared")
        send(agenda + b"t", b"Open tasks   3 matches")
        check(b"q", "!" + topics.replace("TODO Parent", "DONE Parent"))
    bulk = root / "bulk"
    (bulk / "org").mkdir(parents=True)
    team = bulk / "org" / "other.org"
    team.write_text("* TODO Other\n")
    local = bulk / "local.org"
    recurring = f"* TODO Walk\nSCHEDULED: {stamp(0, ' +1d')}\n"
    with editor(local, recurring) as (send, check):
        send(agenda + b"a", b"Week   7 matches")
        send(b"*", b"1 marked")
        send(b"u", b"0 marked")
        send(b"vt*", b"2 marked")
        send(b"Bs+1\r", b"Type yes")
        send(b"no\r", b"Cancelled")
        team.write_text("* TODO Changed\n")
        send(b"Bs+1\ryes\r", b"Result changed on disk")
        send(b"g", b"TODO Changed")
        send(b"U*", b"2 marked")
        send(b"BtNEXT\ryes\r", b"Unknown task keyword")
        send(b"g*", b"2 marked")
        send(b"Bs+1\ryes\r", b"Updated 2 headings in 2 files")
        assert team.read_text() == "* TODO Changed\n" and local.read_text() == recurring
        send(b"s", b"Saved 2 buffers")
        assert f"SCHEDULED: <{day(1)}" in team.read_text()
        assert f"SCHEDULED: <{day(1)}" in local.read_text() and " +1d>" in local.read_text()
        send(b"q" + undo + b"\x15\x18s", b"Saved 2 buffers")
        assert team.read_text() == "* TODO Changed\n" and local.read_text() == recurring
    team.write_text("#+STARTUP: nologdone\n* TODO Team\n")
    with editor(local, "#+STARTUP: logdone\n* TODO Local\n") as (send, check):
        send(agenda + b"t*", b"2 marked")
        send(b"BtDONE\ryes\r", b"Updated 2 headings in 2 files")
        send(b"s", b"Saved 2 buffers")
        assert team.read_text() == "#+STARTUP: nologdone\n* DONE Team\n"
        assert local.read_text().startswith("#+STARTUP: logdone\n* DONE Local\nCLOSED: [")
    settings = "#+STARTUP: lognotedone logdrawer\n"
    team.write_text(settings + "* TODO Team\n")
    with editor(local, settings + "* TODO Local\n") as (send, check):
        send(agenda + b"t*", b"2 marked")
        send(b"BtDONE\ryes\r", b"local.org / Local  Log note")
        send(b"First\r", b"other.org / Team  Log note")
        send(cancel, b"cancelled")
        send(b"q" + agenda + b"t", b"Open tasks   2 matches")
        send(b"U*", b"2 marked")
        send(b"BtDONE\ryes\rLocal note\rTeam note\r", b"Updated 2 headings in 2 files")
        send(b"s", b"Saved 2 buffers")
        for file, label in [(team, "Team"), (local, "Local")]:
            text = file.read_text()
            assert ":LOGBOOK:\n- CLOSING NOTE" in text and f"  {label} note\n:END:" in text and "First" not in text
        send(b"q" + undo + b"\x15\x18s", b"Saved 2 buffers")
        assert team.read_text() == settings + "* TODO Team\n"
        assert local.read_text() == settings + "* TODO Local\n"
        send(agenda + b"t/Local\r", b"1 matches")
        send(b"z", b"Log note")
        send(b"Review\r", b"Note added")
        send(b"s", b"Saved 1 buffer")
        assert "- Note taken on" in local.read_text() and "  Review\n:END:" in local.read_text()
    with editor(path, "* TODO Start\nExtra line\n* Later :ARCHIVE:\n** TODO Hidden\n") as (send, check):
        send(agenda + b"TTODO\r", b"Open tasks  TODO   1 matches")
        send(b"E", b"Extra line")
        send(b"A", b"Hidden")
        send(b"q" + agenda + b"M+team\r", b"Tagged tasks  +team   1 matches")
        send(b"-", b"Priority updated")
        send(b"s", b"Saved 1 buffer")
        assert "WAITING [#B] Publish" in other.read_text()
        send(b"+", b"Priority updated")
        send(b"q" + save, b"Saved")
        assert "WAITING [#A] Publish" in other.read_text()
    # Exclusions override both default directory scanning and open files.
    # Remembered paths survive a new process, independently of recentf.
    state = dict(CHEZ_EDITOR_STATE=str(root / "state"))
    with editor(path, "* TODO Outside\n", **state) as (send, check):
        send(b"\x03[", b"Added to agenda")
        send(mx + b"org-cycle-agenda-files\r", b"Agenda file:")
        send(b"\x03]", b"Removed from agenda")
        send(agenda + b"t", b"Open tasks   1 matches")
        send(b"q", b"Cancelled")
    scratch = root / "unrelated.txt"
    with editor(scratch, "plain", **state) as (send, check):
        send(b"dirty" + agenda + b"t", b"TODO Outside")
        send(b"t", b"DONE   C-x C-s")
        send(save, b"Saved 1 buffer")
        assert path.read_text() == "* DONE Outside\n" and scratch.read_text() == "plain"
        send(b"q\x15\x18s", b"Saved 1 buffer")
        assert scratch.read_text() == "dirtyplain"
    clocks = (f"* DONE Review\nCLOSED: [{day(0)} 11:00]\n:LOGBOOK:\n"
              f"CLOCK: [{day(-1)} 23:30]--[{day(0)} 00:45] =>  1:15\n:END:\n"
              f"* TODO Work\n:PROPERTIES:\n:ID: test\n:END:\n"
              f"#+begin_src\nCLOCK: [{day(0)} 00:00]\n#+end_src\n")
    with editor(path, clocks) as (send, check):
        send(agenda + b"ad", b"Day")
        send(b"l", b"Clock 0:45")
        send(b"", b"11:00  Closed")
        send(b"R", b"Clocked 0:45")
        send(b"b", b"Clocked 0:30")
        send(b"G", b"08:00")
        send(b"vy\x01", b"Year")
        send(b"q" + agenda + b"t/Work live.org\r", b"1 matches   / Work live.org")
        send(b"nI", b"Clock started")
        send(b"I", b"Already clocked in")
        send(b"O", b"Clock stopped")
        send(b"s", b"Saved 1 buffer")
        text = path.read_text()
        assert ":ID: test\n:END:\n:LOGBOOK:\nCLOCK: [" in text and text.count(" =>  ") == 2, text
        send(b"q" + b"\x03\x18\t", b"Clock started")
        send(b"\x1b<\x03\x18\n", b"Running clock")
        check(b"\x03\x18\x11", text)
    with editor(path, "#+STARTUP: lognoteclock-out\n* TODO Work\n") as (send, check):
        send(b"\x0e\x03\x18\t", b"Clock started")
        send(b"\x03\x18\x0f", b"Log note")
        send(b"Review\r" + save, b"Saved")
        assert "\n- Review\n:END:\n" in path.read_text()
    for entry in ("* TODO Brief", "* TODO Brief\r\n:PROPERTIES:\r\n:ID: short\r\n:END:\r\nnotes\r\n"):
        with editor(path, entry) as (send, check):
            send(b"\x03\x18\t", b"Clock started")
            check(b"\x03\x18\x11", entry)
    print("Agenda spans, recurring and overdue tasks, tags, search, live edits and stale checks passed")
