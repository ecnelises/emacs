# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise Org structural edits and a live/disk agenda on an isolated PTY."""
from contextlib import contextmanager
from datetime import date, timedelta
import fcntl
import json
import os
from pathlib import Path
import pty
import re
import select
import struct
import subprocess
import sys
from tempfile import TemporaryDirectory
import termios
import time

embedded = sys.argv[1] == "--embedded"
command = [Path(sys.argv[2]).resolve(), "-nw"] if embedded else [Path(sys.argv[1]).resolve(), *sys.argv[2:]]
scheme = Path(sys.argv[3]).resolve() if embedded else Path(sys.argv[-2]).resolve().parent
save, undo, redo, cancel = b"\x18\x13", b"\x18u", b"\x1b\x1f", b"\x07"
outline = b"\x03\x18"
prop, unprop, priority = (outline + key for key in (b"p", b"D", b"!"))
mark = b"\x03,m"
schedule, deadline, tags = b"\x03\x13", b"\x03\x04", b"\x03\x11"
today, agenda = b"\x03A", b"\x03ao"
todo = b"\x03\x14"
week = b"\x03aw"
refile = b"\x03\x17"
insert_link, open_link = b"\x03\x0c", b"\x03\x0f"


@contextmanager
def editor(path, initial, extra=None, capture=None, **environment):
    path.write_bytes(initial.encode())
    master, slave = pty.openpty()
    pending = b""
    env = dict(HOME=str(path.parent), CHEZ_EDITOR_STATE="off", XDG_CONFIG_HOME=str(path.parent),
               PATH="/usr/bin:/bin", TERM="xterm-256color", LC_ALL="en_US.UTF-8")
    env.update(environment)
    if extra or capture:
        profile = path.parent / "test.scm"
        source = (scheme / "init.scm").read_text()
        if extra:
            source = source.replace("(consult-commands)", f"(consult-commands {json.dumps(str(extra))})")
        if capture:
            source = source.replace("(org-commands)", f'(org-commands "archive.org" {json.dumps(str(capture))})')
        profile.write_text(source)
        env["CHEZ_EDITOR_PROFILE"] = str(profile)

    def send(keys, marker):
        nonlocal pending
        data = keys
        while data:
            data = data[os.write(master, data):]
        end = time.monotonic() + 6
        while marker not in pending:
            if not select.select([master], [], [], max(0, end - time.monotonic()))[0]:
                raise AssertionError((keys, marker, pending[-700:]))
            data = os.read(master, 65536)
            assert data, pending[-700:]
            pending += data
        pending = pending.split(marker, 1)[1]

    def check(keys, expected, file=path):
        send(keys + save, b"Saved")
        assert file.read_bytes() == expected.encode(), (keys, file.read_bytes(), expected)

    try:
        fcntl.ioctl(master, termios.TIOCSWINSZ, struct.pack("HHHH", 20, 130, 0, 0))
        with subprocess.Popen([*command, path], stdin=slave, stdout=slave, stderr=slave,
                              cwd=path.parent, env=env) as child:
            try:
                send(b"", b"C-x C-s save")
                yield send, check
                send(b"\x18\x03", b"\x1b[?1049l")
                assert child.wait(timeout=2) == 0
            finally:
                if child.poll() is None:
                    child.kill()
    finally:
        os.close(master)
        os.close(slave)


def stamp(day):
    return day.isoformat() + " " + "Sun Mon Tue Wed Thu Fri Sat".split()[(day.weekday() + 1) % 7]


with TemporaryDirectory() as folder:
    base = Path(folder).resolve()
    path = base / "tasks.org"
    planning = "#+STARTUP: logdone\r\n* TODO 写作\r\nSCHEDULED: <2026-02-02 Mon>"
    with editor(path, planning) as (send, check):
        send(b"\x0e" + todo + save, b"Saved")
        logged = path.read_bytes().decode()
        assert re.sub(r"CLOSED: \[\d{4}-\d\d-\d\d \w+ \d\d:\d\d\] ", "", logged) == planning.replace("TODO", "DONE")
        assert "CLOSED: [" in logged
        check(undo, planning)
        check(redo + todo, planning.replace("TODO ", ""))
    with editor(path, "#+STARTUP: logdone nologdone\n* TODO X") as (send, check):
        check(b"\x0e" + todo, "#+STARTUP: logdone nologdone\n* DONE X")
    odd = "#+STARTUP: odd\n* Parent\n* Other"
    with editor(path, odd) as (send, check):
        check(b"\x0e" + outline + b"CWrite", odd.replace("* Other", "*** TODO Write\n* Other"))
        check(undo + undo + b"\x0e" + outline + b"r", odd.replace("* Other", "*** Other"))
        check(outline + b"l", odd)
    # Closing notes, planning changes, repeat and refile logs are part of
    # the same undo step as the originating command, even at bare EOF.
    def mask_log(text):
        return re.sub(r"\[\d{4}-\d\d-\d\d \w+ \d\d:\d\d\]", "[stamp]", text)

    before = "#+STARTUP: lognotedone logdrawer\r\n* TODO 写作"
    with editor(path, before) as (send, check):
        send(b"\x0e" + todo, b"Log note")
        send(cancel, b"cancelled")
        check(b"", before)
        send(todo + "完成\r".encode() + save, b"Saved")
        assert mask_log(path.read_bytes().decode()) == (before.replace("TODO", "DONE") +
            "\r\nCLOSED: [stamp]\r\n:LOGBOOK:\r\n- CLOSING NOTE [stamp] \\\\\r\n  完成\r\n:END:")
        check(undo, before)
    before = "#+STARTUP: lognotereschedule logredeadline logdrawer nologstatesreversed\n* TODO X\n" \
             "SCHEDULED: <2026-01-01 Thu> DEADLINE: <2026-01-02 Fri>\nBody"
    with editor(path, before) as (send, check):
        send(b"\x0e" + schedule + b"2026-03-04\r", b"Log note")
        send(b"Moved\r" + deadline + b"-\r" + save, b"Saved")
        assert mask_log(path.read_text()).endswith(
            'SCHEDULED: <2026-03-04 Wed>\n:LOGBOOK:\n- Rescheduled from "[2026-01-01 Thu]" on [stamp] \\\\\n'
            '  Moved\n- Removed deadline, was "[2026-01-02 Fri]" on [stamp]\n:END:\nBody')
        check(undo + undo, before)
    before = "#+STARTUP: nologrepeat\n* TODO X\nSCHEDULED: <2026-01-01 Thu +1d>"
    with editor(path, before) as (send, check):
        check(b"\x0e" + todo, before.replace("01 Thu", "02 Fri"))
    before = "#+STARTUP: logrefile\n* Source\nBody\n* Target"
    with editor(path, before) as (send, check):
        send(b"\x0e" + refile + b"Target\r" + save, b"Saved")
        assert mask_log(path.read_text()).endswith("* Target\n** Source\n- Refiled on [stamp]\nBody")
        check(undo, before)
    footnote = outline + b"f"
    move = b"\x0e\x0e\x05\x02\x02"
    for config, reply, result in [
        ("fninline", b"", "Body[fn:1:!] X"),
        ("fnanon", b"", "Body[fn::!] X"),
        ("fninline fnconfirm", b"\r", "Body[fn:1:!] X"),
        ("fninline fnprompt", b"cite\r", "Body[fn:cite:!] X"),
        ("fnlocal", b"", "Body[fn:1] X\r\n\r\n[fn:1]! "),
    ]:
        before = f"#+STARTUP: {config}\r\n* H\r\nBody X\r\n** Next\r\ny\r\n"
        with editor(path, before) as (send, check):
            check(move + footnote + reply + b"!", before.replace("Body X", result))
            check(undo + undo, before)
    before = "#+TITLE: Demo\n* H\nBody X\n** Next\ny\n"
    expected = before.replace("Body X", "Body[fn:1] X") + "\n* Footnotes\n\n[fn:1] \n"
    with editor(path, before) as (send, check):
        check(move + footnote, expected)
        send(footnote, b"Footnote reference")
        send(footnote, b"Footnote definition")
        check(b"\x1bxorg-footnote-delete\r", before + "\n* Footnotes\n")
        check(undo, expected)
    before = "A[fn:8] B[fn:3] C[fn:8]\n#+begin_example\n[fn:8]\n#+end_example\n* Footnotes\n\n[fn:3] 乙\n[fn:8] 甲\n"
    with editor(path, before) as (send, check):
        check(b"\x15" + footnote + b"r\x15" + footnote + b"s",
              "A[fn:1] B[fn:2] C[fn:1]\n#+begin_example\n[fn:8]\n#+end_example\n\n* Footnotes\n\n[fn:1] 甲\n\n[fn:2] 乙\n")
        check(undo + undo, before)
    # One subtree transaction includes nested headings and opaque metadata.
    # Transfer the separator at the join when the last node ends without LF.
    left = ("* TODO 前端 😀\r\n:PROPERTIES:\r\n:ID: 锚点\r\n:END:\r\n"
            "** 子树\r\n#+begin_src text\r\n* TODO literal\r\n#+end_src")
    right = "* TODO 后端"
    original = left + "\r\n" + right
    changed = right + "\r\n" + left
    with editor(path, original) as (send, check):
        send(outline + b"u", b"No previous sibling")
        send(outline + b"l", b"Already a top-level heading")
        check(mark + outline + b"j", changed)
        check(undo, original)
        check(redo, changed)
        check(b"X", right + "\r\nX")  # The moved region remains selected.
        check(undo + b"\x18\x18" + outline + b"u", original)
        check(b"Y", "Y" + right)  # Reverse direction stays selected too.

    original = "* Project\n** A\n*** Work\n** B\nbody\n* Last\n"
    promoted = "* Project\n** B\nbody\n* A\n** Work\n* Last\n"
    with editor(path, original) as (send, check):
        check(b"\x0e\x05" + outline + b"l" + b"!", promoted.replace("* A\n", "* A!\n"))
        check(undo, promoted)
        check(outline + b"r", "* Project\n** B\nbody\n** A\n*** Work\n* Last\n")
        check(outline + b"u", original)
        check(outline + b"C" + "新增".encode(), original.replace("** B", "*** TODO 新增\n** B"))
        check(outline + b"nNext", original.replace("** B", "*** TODO 新增\n*** TODO Next\n** B"))
        send(mark + b"\x18nn" + outline + b"j", b"Widen the Org buffer first")
        send(b"\x18nw", b"Widened")
        send(b"\x18h" + outline + b"u", b"Select only one Org subtree")

    # Refile moves a complete subtree, protects descendants from being
    # chosen as targets, and keeps point and mark attached to the move.
    tail = "* Target\r\n** Inbox\r\n*** Work"
    before = left + "\r\n" + tail
    after = tail + "\r\n*** TODO" + left[len("* TODO"):].replace("** 子树", "**** 子树")
    with editor(path, before) as (send, check):
        send(refile, b"Refile under 1/3")
        send(cancel, b"Cancelled")
        check(mark + refile + b"inbox\r", after)
        check(b"!", tail + "\r\n!")
        check(undo + undo, before)

    before = "* Inbox\n* Project\n** Work\n**** Task\nbody"
    after = "* Inbox\n** Task\nbody\n* Project\n** Work"
    with editor(path, before) as (send, check):
        check(b"\x0e\x0e\x0e\x06" + refile + b"inbox\r", after)
        send(refile + b"inbox\r", b"Already the last child")
        check(b"!", after.replace("** Task", "!** Task"))
        check(undo + undo, before)

    # Edits touch only the selected date or tag field. Time and repeaters,
    # the other planning terms, the property drawer and body stay verbatim.
    original = ("* TODO 数据    :old: \r\n  CLOSED: [2023-12-01 Fri]  SCHEDULED: <2026-01-02 Fri 15:00 +1w>\r\n"
                "DEADLINE: <2026-02-01>\r\n:PROPERTIES:\r\n:ID: Sample\r\n:END:\r\nbody\r\n")
    with editor(path, original) as (send, check):
        send(schedule + b"2026-02-29\r", b"Expected YYYY-MM-DD")
        send(deadline + cancel, b"cancelled")
        scheduled = original.replace("2026-01-02 Fri", "2028-02-29 Tue")
        check(b"\x13body\n" + schedule + b"2028-02-29\r", scheduled)
        check(undo, original)
        check(redo, scheduled)
        assigned = scheduled.replace(":old:", ":dev:中文:@home:")
        check(tags + "dev:中文 dev @home\r".encode(), assigned)
        check(b"!", assigned.replace("body", "!"))  # Search selection followed metadata changes.
        check(undo + tags + b"-\r", scheduled.replace("    :old:", ""))
        final = scheduled.replace("    :old:", "").replace("DEADLINE: <2026-02-01>\r\n", "")
        check(deadline + b"-\r", final)
        check(schedule + b"-\r", final.replace("  SCHEDULED: <2028-02-29 Tue 15:00 +1w>", ""))

    with editor(path, "* TODO Solo") as (send, check):
        original = "* TODO Solo"
        now = date.today()
        plan = original + "\nSCHEDULED: <" + stamp(now + timedelta(days=2)) + ">"
        check(schedule + b"+2\r", plan)
        check(deadline + b"-1\r", plan + " DEADLINE: <" + stamp(now - timedelta(days=1)) + ">")
        check(schedule + b"-\r", original + "\nDEADLINE: <" + stamp(now - timedelta(days=1)) + ">")
        check(deadline + b"-\r", original)
        check(outline + b"nB", original + "\n* TODO B")

    # Local drawers follow the complete planning section and retain an
    # unterminated final line. A deleted last property takes the drawer
    # with it. Failed input and declined confirmation never write text.
    original = "* TODO 原样\r\n  CLOSED: [2024-04-01 Mon]\r\n  DEADLINE: <2030-02-21>"
    added = original + "\r\n  :PROPERTIES:\r\n  :OWNER: 小明\r\n  :END:"
    with editor(path, original) as (send, check):
        send(unprop, b"No local properties")
        send(prop + b"END\r", b"Invalid property name")
        send(prop + b"own:er\r", b"Invalid property name")
        send(prop + b"owner\r\r", b"nonempty single-line")
        check(prop + "owner\r小明\r".encode(), added)
        check(undo, original)
        check(redo, added)
        send(unprop + b"own\rno\r", b"Cancelled")
        check(b"", added)
        check(unprop + b"own\ryes\r", original)
        check(undo, added)

    original = ("* P\n** TODO\tTask :tag:\r\n  :properties:\r\n  :CUSTOM_ID: one\r\n"
                "  :Owner:\t  Old   \r\n  :args+: x\r\n  :args+: y\r\n"
                "  :header-args:python: :results silent\r\n  :end:\r\nBody\r\n"
                "** Child\n:PROPERTIES:\n:OWNER: different\n:END:\n")
    changed = original.replace("Old", "新 值")
    assigned = changed.replace("  :end:", "  :ID: 123\r\n  :end:")
    with editor(path, original) as (send, check):
        send(b"\x13Body\n" + prop, b"Property 1/3")
        send(b"own", b"Add OWN")
        check(b"\x0e\r" + "新 值\r".encode(), changed)  # Partial completion.
        check(prop + b"id\r123\r", assigned)  # Must not replace CUSTOM_ID.
        check(b"!", assigned.replace("Body", "!"))
        check(undo + unprop + b"owner\ryes\r", assigned.replace("  :Owner:\t  新 值   \r\n", ""))
        check(undo + undo + undo, original)

    for drawer, reason in [
        (":PROPERTIES:\n:ID: old\n:id: two\n:END:", b"Duplicate ID"),
        (":PROPERTIES:\n:ID:old\n:END:", b"Malformed property"),
        (":PROPERTIES:\n:ID: old\n:END:\n:PROPERTIES:\n:END:", b"Misplaced"),
        ("body\n:PROPERTIES:\n:ID: old\n:END:", b"Misplaced"),
        ("SCHEDULED: tomorrow", b"Ambiguous"),
    ]:
        original = "* Task\n" + drawer
        with editor(path, original) as (send, check):
            send(prop, reason)
            check(b"", original)
    example = "\n#+begin_example\n:PROPERTIES:\n:BAD:\n:END:\n#+end_example\n"
    with editor(path, "* Task" + example) as (send, check):
        check(prop + b"id\r123\r", "* Task\n:PROPERTIES:\n:ID: 123\n:END:" + example)
        check(unprop + b"\ryes\r", "* Task" + example)

    original = "* DONE\tTask :home:\r\n:PROPERTIES:\r\n:ID: abc\r\n:END:\r\nbody"
    with editor(path, original) as (send, check):
        send(priority + b"a1\r", b"Choose A, B, C")
        check(b"\x13body\n" + priority + b"b\r", original.replace("Task", "[#B] Task"))
        check(priority + b"A\r", original.replace("Task", "[#A] Task"))
        check(priority + b"-\r", original)
        check(undo + b"!", original.replace("Task", "[#A] Task").replace("body", "!"))
    with editor(path, "* TODO [#B] [#A] Oops\n") as (send, check):
        send(priority, b"Malformed or duplicate Org priority")
    with editor(path, "* Topic") as (send, check):
        check(b"\x13Topic\n" + priority + b"c\r!", "* [#C] !")
        check(undo + undo, "* Topic")

    # A supplied time or repeater changes that component only. Completing
    # the task advances both timestamps and writes one last-repeat stamp.
    old = ("* TODO 账单\r\n  SCHEDULED: <2028-01-31 Mon 09:00 +1m -1d> "
           "DEADLINE: <2028-02-29 +1y>\r\n  :PROPERTIES:\r\n  :ID: 名字\r\n"
           "  :LAST_REPEAT: [2018-01-01 Mon]\r\n  :END:\r\nBody\r\n** TODO Child")
    with editor(path, old) as (send, check):
        send(schedule + b"today +0d\r", b"Use +N")
        send(schedule + b"today 24:00\r", b"Use DATE")
        changed = old.replace("09:00 +1m", "08:25 ++2w")
        check(schedule + b"2028-01-31 08:25 ++2w\r", changed)
        check(schedule + b"2028-01-31 once\r", changed.replace(" ++2w", ""))
        check(undo + undo, old)
        send(b"\x13Body\r" + todo + save, b"Saved")
        repeated = path.read_bytes().decode()
        masked = re.sub(r"\[" + stamp(now) + r" \d\d:\d\d\]", "[stamp]", repeated)
        assert masked == (old.replace("2028-01-31 Mon", "2028-03-02 Thu")
                          .replace("2028-02-29 +1y", "2029-03-01 Thu +1y")
                          .replace("[2018-01-01 Mon]", "[stamp]")
                          .replace("Body", '- State "DONE"       from "TODO"       [stamp]\r\nBody')), masked
        check(b"!", repeated.replace("Body", "Body!"))
        check(undo + undo, old)
        check(redo, repeated)

    old = "* TODO Drill\nSCHEDULED: <2000-01-01 ++1d> DEADLINE: <2000-01-01 .+2w>"
    with editor(path, old) as (send, check):
        send(todo + save, b"Saved")
        repeated = path.read_text()
        assert ("SCHEDULED: <" + stamp(now + timedelta(days=1)) + " ++1d> DEADLINE: <" +
                stamp(now + timedelta(days=14)) + " .+2w>\n:PROPERTIES:\n:LAST_REPEAT: [") in repeated
        assert '\n:END:\n- State "DONE"       from "TODO"       [' in repeated
        check(undo, old)

    ambiguous = "* TODO Bad\nSCHEDULED: <2028-01-01 +1d ++1w>"
    with editor(path, ambiguous) as (send, check):
        send(todo, b"More than one repeater")
        check(b"", ambiguous)

    malformed = "* TODO A\nDEADLINE: <2026-04-30> DEADLINE: <2026-05-30>\n"
    with editor(path, malformed) as (send, check):
        send(deadline + b"-\r", b"Ambiguous")
        send(tags + b"bad!\r", b"Invalid character")
        check(b"", malformed)

    missing = "* TODO A\nSCHEDULED: <2026-04-30 Thu DEADLINE: <2026-05-30>\n"
    with editor(path, missing) as (send, check):
        send(schedule + b"-\r", b"Ambiguous")
        send(agenda + b"invalid", b"Open TODOs 1/1")
        send(cancel + today, b"No candidates")
        check(b"", missing)

    # Field movement skips rules. Unicode display cells determine the
    # padding while scalar positions determine where typing resumes.
    table = "| 地区|A|\r\n|--+--|\r\n|😀|e\u0301|"
    aligned = "| 地区 | A |\r\n|------+---|\r\n| 😀   | e\u0301 |"
    with editor(path, table) as (send, check):
        check(b"\x03\x03", aligned)
        check(undo, table)
        check(redo, aligned)
        send(b"\x1b[Z", b"First table field")
        check(b"\t" + outline + b"f" + outline + b"fX", aligned.replace("😀 ", "X😀"))
        check(undo + b"\x1bxorg-table-previous-field\rQ", aligned.replace("A", "QA"))
        check(undo + outline + b"f" + outline + b"f" + outline + b"fZ",
              aligned + "\r\n| Z    |   |")
        check(undo + undo, aligned)

    with editor(path, "| a | b|\n| 1 |\nOther") as (send, check):
        check(b"\x03-", "| a | b|\n|---+--|\n| 1 |\nOther")
        check(outline + b"i!", "| a | b |\n| ! |   |\n|---+---|\n| 1 |   |\nOther")
        check(undo + undo + undo, "| a | b|\n| 1 |\nOther")

    literal = "#+begin_example\n| not|a table|\n#+end_example\n"
    with editor(path, literal) as (send, check):
        send(b"\x0e" + outline + b"i", b"Place point in an Org table")
        check(b"", literal)

    # An open example block may hide real headings. No partial rewrite.
    broken = "* Root\n#+begin_src text\n* TODO Fake\n"
    with editor(path, broken) as (send, check):
        send(outline + b"j", b"Unclosed Org block")
        check(b"", broken)

    # The day view includes pending schedules and overdue deadlines.
    # Unopened files remain on disk until a result is accepted.
    extra = base / "other.org"
    future = "* TODO Future\nDEADLINE: <2099-01-01>\n"
    disk = ("* TODO Past :ops:\nDEADLINE: <2000-01-01>\n* TODO Pending\nSCHEDULED: <2001-01-01>\n"
            "* DONE Skip\nDEADLINE: <1999-01-01>\n#+begin_example\n* TODO Fake\n"
            "DEADLINE: <1999-01-01>\n#+end_example\n")
    extra.write_text(disk)
    source = "* TODO Live\n* TODO Floating\n" + future
    with editor(path, source, extra) as (send, check):
        send(schedule + b"today\r", b"SCHEDULED: updated")
        send(today, b"Agenda today 1/3")
        send(b"overdue :ops:", b"Agenda today 1/1")
        extra.write_text(disk + "\n")
        send(b"\r", b"changed")
        send(agenda, b"Open TODOs 1/5")
        send(b"undated", b"Open TODOs 1/1")
        send(cancel + agenda + b"upcoming", b"Open TODOs 1/1")
        send(cancel + today + b"live today", b"Agenda today 1/1")
        check(b"\r\x03\x14", source.replace("TODO Live", "DONE Live\nSCHEDULED: <" + stamp(date.today()) + ">"))
        send(today, b"Agenda today 1/2")
        check(b"\r\x03\x14", disk.replace("TODO Past", "DONE Past") + "\n", extra)

    # Exactly one occurrence per heading per day. Restart intervals depend
    # on completion. Appointments can be on a heading or in its body.
    def after(days):
        return stamp(now + timedelta(days=days))

    extra.write_text(f"* Birthday <{after(2)} 20:00>\n* Standup\n<{after(0)} 08:00>\n"
                     f"* Code\n#+begin_src text\n<{after(0)}>\n#+end_src\n"
                     f"* Older\n[{after(0)}]\n* DONE Skip <{after(0)}>\n")
    work = (f"* TODO Daily\nSCHEDULED: <{after(0)} +1d> DEADLINE: <{after(3)}>\n"
            f"* TODO Twice\nSCHEDULED: <{after(2)} +2d>\n"
            f"* TODO Read\nSCHEDULED: <{after(0)} .+1d>\n"
            f"* TODO Late\nDEADLINE: <{after(-1)}>\n"
            f"* TODO Later\nDEADLINE: <{after(7)}>\n")
    with editor(path, work, extra) as (send, check):
        send(agenda, b"Open TODOs 1/5")
        send(cancel + today, b"Agenda today 1/4")
        send(b"standup", b"Agenda today 1/1")
        send(cancel + week, b"Agenda 7 days 1/14")
        send(b"daily", b"Agenda 7 days 1/7")
        send(cancel + week + b"twice", b"Agenda 7 days 1/3")
        send(b" " + after(4)[:10].encode(), b"Agenda 7 days 1/1")
        check(b"\r" + tags + b"here\r", work.replace("Twice", "Twice :here:"))
        send(week + b"birthday", b"Agenda 7 days 1/1")
        expected = extra.read_text().replace("Birthday", "TODO Birthday")
        check(b"\r" + todo, expected, extra)

    # Capture from a non-Org buffer goes into the configured destination.
    # The new task is visible before saving and its entry undoes together.
    inbox = "* Existing\r\nBody"
    extra.write_bytes(inbox.encode())
    with editor(base / "notes.txt", "untouched", extra, extra) as (send, check):
        send(b"\x03WC" + "买菜\r".encode(), b"Task added")
        send(b"\x03Ww", b"Agenda 7 days 1/1")
        send(cancel + b"A", b"Agenda today 1/1")
        assert extra.read_bytes() == inbox.encode()
        check(b"\r", inbox + "\r\n* TODO 买菜\r\nSCHEDULED: <" + stamp(now) + ">\r\n", extra)
        check(undo, inbox, extra)

    # Empty description adopts the selected text. The heading can have
    # metadata that is absent from the link. Following it edits no bytes.
    original = "中文 😀\r\n* TODO [#A] 目标 :work:\r\n"
    linked = "[[*目标][中文 😀]]\r\n* TODO [#A] 目标 :work:\r\n"
    with editor(path, original) as (send, check):
        check(b"\x13" + "中文 😀\n".encode() + insert_link + "*目标\r\r".encode(), linked)
        check(undo, original)
        check(redo + open_link + todo, linked.replace("TODO", "DONE"))

    body = "* Inbox\n:PROPERTIES:\n:CUSTOM_ID: place\n:ID: 1234\n:END:\n"
    for target in ("#place", "id:1234", "Inbox"):
        original = "[[" + target + "]]\n" + body
        with editor(path, original) as (send, check):
            check(open_link + todo, original.replace("* Inbox", "* TODO Inbox"))
    with editor(path, "[[*Topic]]\n* Topic\n* Topic") as (send, check):
        send(open_link, b"Choose heading 1/2")
        check(b"3\r" + todo, "[[*Topic]]\n* Topic\n* TODO Topic")

    with editor(path, "[[*First]][[*Second]]\n* First\n* Second") as (send, check):
        check(b"\x06" * 10 + open_link + todo, "[[*First]][[*Second]]\n* First\n* TODO Second")
    with editor(path, "#+begin_example\n[[file:tasks.org]]\n#+end_example") as (send, check):
        send(b"\x0e" + open_link, b"Link inside a literal block")

    with editor(path, "[[file:tasks.org::*OldNew]]\n* Old") as (send, check):
        check(b"\x0e\x05New\x01\x10" + open_link + todo, "[[file:tasks.org::*OldNew]]\n* TODO OldNew")

    linked_file = base / "linked 资料.org"
    for suffix, expected in (("", "!top\n* Item\nend"), ("::*Item", "top\n!* Item\nend"),
                             ("::3", "top\n* Item\n!end")):
        linked_file.write_text("top\n* Item\nend")
        target = ("~/" if suffix == "::3" else "") + linked_file.name + suffix
        with editor(path, "[[file:" + target + "][note]]") as (send, check):
            send(open_link, b"Opened Org file link")
            check(b"!", expected, linked_file)

    for target, reason in [
        ("file:missing.org", b"existing local file"),
        ("file://host/note", b"Invalid local file"),
        ("file:linked 资料.org::99", b"line outside file"),
        ("*Missing", b"heading not found"),
        ("elisp:example", b"Unsupported Org link"),
        ("https://name@host.invalid/home", b"Invalid HTTP link"),
    ]:
        original = f"[[{target}]]"
        with editor(path, original) as (send, check):
            send(open_link, reason)
            check(b"", original)
    assert not (base / "missing.org").exists()

    # Replace the OS opener with an offline recorder. The URL is a single
    # literal argument and declining must never launch a process.
    browser = base / "test browser"
    record = base / "visited"
    browser.write_text('#!/bin/sh\nset -eu\ntest "$#" = 1\nprintf %s "$1" > "$HOME/visited"\n')
    browser.chmod(0o700)
    uri = "https://example.invalid/a?name=$HOME&n=1#part"
    with editor(path, "", CHEZ_EDITOR_ORG_BROWSER=str(browser)) as (send, check):
        send(insert_link + b"not]valid\r", b"without brackets")
        check(insert_link + uri.encode() + b"\rExample\r", f"[[{uri}][Example]]")
        send(open_link, b"Type yes")
        send(b"no\r", b"Cancelled")
        assert not record.exists()
        send(open_link + b"yes\r", b"Sent URL to browser")
        assert record.read_text() == uri

    # A remote document must never resolve its links against the local
    # filesystem or start the local browser. Its own headings still work.
    ssh = base / "ssh"
    ssh.write_text("#!/bin/sh\n/bin/cat >/dev/null\n"
                   "printf 'CHEZ1 file\\n[[file:tasks.org]]\\n[[https://example.invalid]]\\n"
                   "[[*Here]]\\n* Here\\n'\n")
    ssh.chmod(0o700)
    with editor(path, "", PATH=f"{base}:/usr/bin:/bin") as (send, check):
        send(b"\x18\x06ssh://fixture/doc.org\r", b"Opened SSH file")
        send(open_link, b"Remote Org links")
        send(b"\x0e" + open_link, b"Remote Org links")
        send(b"\x0e" + open_link, b"Org heading")

print("Org planning, recurrences, tables, outline edits, undo, agenda and links passed")
