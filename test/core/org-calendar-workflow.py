# SPDX-License-Identifier: GPL-3.0-or-later
"""Calendar cells, live agenda navigation and checked date edits."""
from datetime import date, timedelta
import os
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, undo
from org_upstream import mx, reference_edits, upstream

browse = b"\x03>"
insert = b"\x03<"
profile = "(import (cf extensions)) (set-default! 'calendar-week-start-day 1)"
movements = [
    ("2024-01-31", "forward-month", "2024-02-29"),
    ("2024-03-31", "backward-month", "2024-02-29"),
    ("2024-02-29", "forward-year", "2025-02-28"),
    ("2000-02-29", "backward-year", "1999-02-28"),
    ("1999-12-31", "forward-day", "2000-01-01"),
    ("2024-03-01", "backward-day", "2024-02-29"),
    ("2024-03-08", "forward-week", "2024-03-15"),
    ("2024-11-04", "backward-week", "2024-10-28"),
]

with TemporaryDirectory() as tmp:
    root = Path(tmp)
    path = root / "dates.org"
    raw = "* 日 [2024-01-31 Wed 08:30-10:00 ++2d -1d]\r\n"
    expected = raw.replace("01-31 Wed", "02-29 Thu")
    into = b"\x06" * 10
    with editor(path, raw, profile) as (send, check):
        send(into + browse, b" Mo Tu We Th Fr Sa Su")
        send(b">", b"Calendar  2024-02-29 Thu")
        send(b"\r", b"Selected 2024-02-29")
        send(insert, b"Calendar date inserted")
        check(b"", expected)
        check(mx("org-toggle-timestamp-type"), expected.replace("[", "<").replace("]", ">"))
        check(undo + undo, raw)
    with editor(path, raw) as (send, check):
        send(into + browse, b"Calendar  2024-01-31")
        for start, op, dest in movements:
            send(b"g" + start.encode() + b"\r", b"Calendar  " + start.encode())
            send(mx("org-calendar-" + op), b"Calendar  " + dest.encode())
        send(b"g2023-02-29\r", b"Expected YYYY-MM-DD")
        send(b"g2024-01-31\r>", b"Calendar  2024-02-29")
        check(insert, expected)
        check(undo, raw)
    print("Calendar grid, leap years, month ends, existing stamp, undo and CRLF passed")

    with editor(path, "* A\n") as (send, check):
        send(b"\x05\x03.?\r", b"Calendar  ")
        send(b"g2027-01-01\r", b"Calendar  2027-01-01")
        check(b"\r", "* A<2027-01-01 Fri>\n")
        check(undo, "* A\n")
        send(b"\x05" + mx("org-timestamp-inactive") + b"?\r", b"Calendar  ")
        send(b"g2027-02-28\rl", b"Calendar  2027-03-01")
        check(b"\r", "* A[2027-03-01 Mon]\n")
        check(undo, "* A\n")
    plan = "* TODO Plan\nSCHEDULED: <2024-01-31 Wed 10:30 +1w> DEADLINE: <2024-05-06 Mon -2d>\n"
    with editor(path, plan) as (send, check):
        send(b"\x03\x13?\r", b"Calendar  2024-01-31")
        check(b">\r", plan.replace("01-31 Wed", "02-29 Thu"))
        check(undo, plan)
        send(b"\x03\x04?\r", b"Calendar  2024-05-06")
        check(b"j\r", plan.replace("05-06", "05-13"))
        check(undo, plan)
        send(b"\x03\x04?\r", b"Calendar  2024-05-06")
        check(b"jq", plan)
    print("Date prompts preserve clocks, repeaters, independent planning fields and support cancellation")

    with editor(path, plan) as (send, check):
        send(b"\x03\x13?\r\x18bdates.org\r", b"1/2")
        send(b"\x1b>fresh\n\x18b*Calendar*\r", b"2/2")
        send(b"j\r", b"Source closed, changed or narrowed")
        check(b"q", plan + "fresh\n")
    print("Stale calendar plan refused after another edit")

    today = date.today()
    tomorrow = today + timedelta(days=1)
    events = f"* Review\n<{today:%Y-%m-%d %a} 09:00>\n* Meeting\n<{tomorrow:%Y-%m-%d %a} 13:00>\n"
    with editor(path, events) as (send, check):
        send(b"\x03aa", b"Week")
        send(b"c", ("Calendar  " + str(today)).encode())
        send(b"l!", b"13:00  Event  Meeting")
        send(b"c", b"Day   1 match")
        send(b"c", ("Calendar  " + str(tomorrow)).encode())
        send(b"q", b"Day   1 match")
        check(b"q", events)
    print("Agenda to calendar to live day view passed")

    if "ORG_SOURCE" in os.environ:
        program = ["(require 'calendar) (calendar)"]
        for start, op, dest in movements:
            y, m, d = map(int, start.split("-"))
            program.append(f"""(calendar-goto-date '({m} {d} {y})) (calendar-{op} 1)
              (let ((day (calendar-cursor-to-date)))
                (princ (format "%04d-%02d-%02d\\n" (nth 2 day) (car day) (nth 1 day))))""")
        assert upstream(root, "", "\n".join(program)).splitlines() == [x[2] for x in movements]
        docs = [
            ("* 日 [2024-|01-31 Wed 08:30-10:00 ++2d -1d]\n", "(org-date-from-calendar)"),
            ("* 日 [2024-|02-29 Thu 08:30-10:00 ++2d -1d]\n", "(org-toggle-timestamp-type)"),
        ]
        a, b = reference_edits(root, docs, "(fset 'org-get-date-from-calendar (lambda () '(2 29 2024)))")
        assert a == docs[1][0] and b == a.replace("[", "<").replace("]", ">"), (a, b)
        print("GNU Emacs Gregorian motion and Org 9.8.13 calendar replacement and type toggle agree")
