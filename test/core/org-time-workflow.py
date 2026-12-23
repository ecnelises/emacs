# SPDX-License-Identifier: GPL-3.0-or-later
"""Active/inactive, repeated, delayed and timed Org tasks."""
from datetime import date, timedelta
import os
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, save, undo
from org_upstream import mx, upstream

todo = b"\x03\x14"
next_line = b"\x0e"
right, left, up, down = (b"\x1b[1;2" + bytes([n]) for n in (67, 68, 65, 66))
prefix = "#+STARTUP: nologrepeat\n#+TODO: TODO WAIT | DONE\n"
cases = [
    ("SCHEDULED: <2028-01-31 Mon 09:00 +1m -1d> DEADLINE: <2028-02-29 +1y>",
     "SCHEDULED: <2028-03-02 Thu 09:00 +1m -1d> DEADLINE: <2029-03-01 Thu +1y>"),
    ("SCHEDULED: <2024-01-31 Wed 21:30-23:15 +5h>",
     "SCHEDULED: <2024-02-01 Thu 02:30-04:15 +5h>"),
    ("SCHEDULED: <2024-01-31 Wed 21:30 +1d/3d --2d>",
     "SCHEDULED: <2024-02-01 Thu 21:30 +1d/3d>"),
    ("SCHEDULED: <2024-10-03 Thu> DEADLINE: <2024-11-04 Mon +3d>",
     "DEADLINE: <2024-11-07 Thu +3d>"),
    ("SCHEDULED: <2026-09-07 Mon +2d> CLOSED: [2019-01-01 Tue]",
     "SCHEDULED: <2026-09-09 Wed +2d>"),
    ("SCHEDULED: <2024-03-07 Thu 23:00-23:10 +2h --4d>\nText <2026-10-01 Thu 17:00 +1d>",
     "SCHEDULED: <2024-03-08 Fri 01:00-01:10 +2h>\nText <2026-10-02 Fri 17:00 +1d>"),
    ("body <2026-03-01 +2w --1d>\n[2025-02-06 Thu +1w]",
     "body <2026-03-15 Sun +2w>\n[2025-02-06 Thu +1w]"),
    ("SCHEDULED: <2024-01-31 Wed +1d>\n:PROPERTIES:\n:REPEAT_TO_STATE: WAIT\n:END:",
     "SCHEDULED: <2024-02-01 Thu +1d>\n:PROPERTIES:\n:REPEAT_TO_STATE: WAIT\n:END:")
]
with TemporaryDirectory() as tmp:
    root = Path(tmp)
    path = root / "time.org"
    for before, after in cases:
        raw = prefix + "* WAIT Task\n" + before + "\n"
        state = "WAIT" if "REPEAT_TO_STATE" in after else "TODO"
        expected = prefix + "* " + state + " Task\n" + after + "\n"
        if "ORG_SOURCE" in os.environ:
            actual = upstream(root, raw, '(forward-line 2) (org-todo "DONE") (princ (buffer-string))')
            assert actual == expected, (actual, expected)
        with editor(path, raw) as (send, check):
            check(next_line*2+todo, expected)
            check(undo, raw)
    print("8 Org 9.8.13 repeater transitions passed")
    raw = "* TODO Task\nSCHEDULED: <2024-03-07 Thu +2h>\n"
    with editor(path, raw) as (send, check):
        send(todo, b"without a clock time")
        check(b"", raw)
    raw = "* TODO Task\nSCHEDULED: <2024-03-07 Thu 23:00 +2h>\nAlso <2025-01-15 Wed +3w>\n"
    with editor(path, raw) as (send, check):
        cancelled = raw.replace("+2h", "+0h").replace("+3w","+0w")
        check(mx("org-cancel-repeaters"), cancelled)
        check(undo, raw)
        check(b"\x1b-"+b"1"+todo, cancelled.replace("* TODO", "* DONE"))
        check(undo, raw)
    raw = "* TODO Task\n正文\n"
    with editor(path, raw) as (send, check):
        check(up, raw.replace("TODO", "TODO [#B]"))
        check(undo, raw)
        check(next_line + right + b"\x17", raw.replace("正文", "文"))
        check(undo, raw)
    raw = "* Meeting\n"
    with editor(path, raw) as (send, check):
        stamp = "<2024-02-29 Thu 23:45-23:55 +1w -1d>"
        check(next_line + b"\x03.2024-02-29 23:45-23:55 +1w -1d\r", raw + stamp)
        send(b"\x01\x03\x19", b"00:10")
        check(right, raw+stamp.replace("02-29 Thu", "03-01 Fri"))
        check(left, raw+stamp)
        check(b"\x1b6\x06"+up, raw+stamp.replace("02-29 Thu", "03-29 Fri"))
        check(b"\x03!2024-04-01 once\r", raw+"[2024-04-01 Mon 23:45-23:55 -1d]")
    raw = "#+STARTUP: logdone\n* TODO A\n"
    with editor(path, raw) as (send, check):
        send(next_line+mx("org-todo-yesterday")+save, b"Saved")
        assert (date.today()-timedelta(1)).isoformat() in path.read_text() and "23:59" in path.read_text()
    print("Stamp entry, selection, shifts, cancellation and yesterday passed")

    def day(n):
        return (date.today()+timedelta(n)).strftime("%Y-%m-%d %a")

    raw = (f"* DONE appointment <{day(0)}>\n* DONE schedule\nSCHEDULED: <{day(0)}>\n"
           f"* DONE deadline\nDEADLINE: <{day(0)}>\n* DONE prior\nSCHEDULED: <{day(-2)}>\n"
           f"* TODO offset\nSCHEDULED: <{day(-2)} -3d>\n* TODO offset2\nSCHEDULED: <{day(-3)} -3d>\n"
           f"* TODO futureOffset\nSCHEDULED: <{day(0)} -1d>\n* TODO repeat\nSCHEDULED: <{day(-7)} ++1w>\n"
           f"* TODO delayed\nDEADLINE: <{day(2)} -1d>\n* TODO alert\nDEADLINE: <{day(3)}>\n"
           f"* TODO regular\nSCHEDULED: <{day(0)} .+1d/3d>\n")
    expected = [7, 1, 2, 2, 1, 1, 1, 2]
    if "ORG_SOURCE" in os.environ:
        counts = upstream(root, raw, """
          (require 'org-agenda)
          (let* ((file (make-temp-file "rev" nil ".org"))
                 (org-agenda-files (list file)) (org-agenda-span 1))
            (unwind-protect
                (progn (write-region (point-min) (point-max) file nil 'silent)
                  (dotimes (i 8)
                    (princ (length (org-agenda-get-day-entries file
                             (calendar-gregorian-from-absolute (+ (org-today) i))
                             :timestamp :deadline :scheduled))) (terpri)))
              (delete-file file)))""")
        assert list(map(int, counts.split())) == expected, counts
    agenda = b"\x03a"
    with editor(path, raw) as (send, check):
        send(agenda + b"a", b"Week   15 matches")
        for i, n in enumerate(expected):
            # The terminal only repaints lines that changed. When the
            # count is unchanged, verify the date and the retained header.
            marker = day(i) if i and n == expected[i-1] else f"Day   {n} matches"
            send(b"d" if i == 0 else b"f", marker.encode())
        check(b"q", raw)
    extra = """(import (cf extensions))
       (set-default! 'org-agenda-skip-scheduled-if-done #t)
       (set-default! 'org-agenda-skip-deadline-if-done #t)
       (set-default! 'org-agenda-skip-timestamp-if-done #t)
       (set-default! 'org-agenda-show-future-repeats 'next)
       (set-default! 'org-agenda-todo-ignore-scheduled 'past)
       (set-default! 'org-agenda-todo-ignore-deadlines 'far)"""
    with editor(path, raw, extra) as (send, check):
        send(agenda + b"a", b"Week   7 matches")
        send(b"d", b"Day   4 matches")
        send(b"vt", b"Open tasks   1 matches")
        check(b"q", raw)
    raw = (f"* TODO Walk\nSCHEDULED: <{day(0)} .+1d/3d>\n:PROPERTIES:\n:STYLE: habit\n:END:\n"
           f":LOGBOOK:\n- State \"DONE\" from \"TODO\" [{day(-1)} 10:00]\n:END:\n"
           f"* TODO Talk\nSCHEDULED: <{day(0)}> DEADLINE: <{day(1)}>\n")
    extra = """(import (cf extensions))
       (set-default! 'org-habit-preceding-days 3)
       (set-default! 'org-habit-following-days 2)
       (set-default! 'org-agenda-skip-scheduled-if-deadline-is-shown #t)"""
    with editor(path, raw, extra) as (send, check):
        send(agenda + b"a", b"Week   3 matches")
        send(b"", b"Habit ..*+..")
        send(b"K", b"Week   2 matches")
        check(b"q", raw)
    print("Eight agenda days, completed entries, delays, habit history and skip policies passed")
