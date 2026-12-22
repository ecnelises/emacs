# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise iCalendar snapshots, the RFC 5545 wire format and GNU Org output."""
from datetime import date
import json
import os
from pathlib import Path
import re
from tempfile import TemporaryDirectory

from editor_pty import editor, undo
from org_upstream import mx, upstream

export = b"\x03\x05c"
profile = """(import (cf extensions))
(set-default! 'org-icalendar-timezone "Asia/Shanghai")
(set-default! 'org-icalendar-include-todo 'all)
(set-default! 'org-icalendar-alarm-time 15)
"""
events = r"""#+TITLE: 日历
#+AUTHOR: Name
#+CATEGORY: Product
* 小组会 :work:desk:
:PROPERTIES:
:ID: team
:LOCATION: B,3;5
:CLASS: PRIVATE
:APPT_WARNTIME: 30
:END:
<2024-01-01 Mon 09:00 +2w>
line 1;
line 2
* Day
:PROPERTIES:
:ID: leap
:END:
<2024-02-28 Wed>--<2024-02-29 Thu>
* TODO [#A] Plan :work:
SCHEDULED: <2024-03-01 Fri> DEADLINE: <2024-03-05 Tue -2d>
:PROPERTIES:
:ID: task
:END:
a project
* Review
DEADLINE: <2024-03-20 Wed 23:00>
:PROPERTIES:
:ID: review
:END:
* DONE Old
CLOSED: [2024-01-01 Mon 12:00]
:PROPERTIES:
:ID: old
:END:
* Trip
:PROPERTIES:
:ID: trip
:TIMEZONE: Europe/London
:DESCRIPTION: multi day
:END:
<2024-01-31 Wed 22:30>--<2024-02-01 Thu 01:00>
<2024-03-05 Tue 09:30-11:00>
* TODO Repeat
DEADLINE: <2024-04-02 Tue +1w -2d>
:PROPERTIES:
:ID: rep
:END:
* TODO Bounded
SCHEDULED: <2024-06-03 Mon 13:30 +1w> DEADLINE: <2024-06-17 Mon>
:PROPERTIES:
:ID: repeatweek
:END:
* COMMENT Hidden
<2024-03-02 Sat>
* Secret :noexport:
<2024-11-30 Sat>
"""


def parse(path):
    raw = path.read_bytes()
    assert raw.endswith(b"END:VCALENDAR\r\n")
    lines = raw.split(b"\r\n")
    for line in lines:
        assert len(line) <= 75 and b"\n" not in line and b"\r" not in line, line
        line.decode()
    text = raw.replace(b"\r\n ", b"").decode().replace("\r\n", "\n")
    assert text.startswith("BEGIN:VCALENDAR\nVERSION:2.0\n")
    assert text.count("BEGIN:VEVENT") == text.count("END:VEVENT")
    assert text.count("BEGIN:VTODO") == text.count("END:VTODO")
    assert text.count("BEGIN:VALARM") == text.count("END:VALARM")
    ids = re.findall(r"^UID:(.*)$", text, re.M)
    assert len(ids) == len(set(ids))
    assert len(re.findall(r"^DTSTAMP:\d{8}T\d{6}Z$", text, re.M)) == len(ids)
    return text


def canonical(text):
    return [s for s in text.replace("\n ", "").splitlines() if not s.startswith(("PRODID:", "DTSTAMP:"))]


with TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    path = root / "meet.org"
    output = root / "meet.ics"
    with editor(path, events, profile) as (send, check):
        send(export + b"f", b"Exported ")
        text = parse(output)
        assert text.count("BEGIN:VEVENT") == 5 and text.count("BEGIN:VTODO") == 4, text
        assert "DTEND;VALUE=DATE:20240301\n" in text
        assert "DTEND:20240321T010000" in text
        assert "DTSTART;TZID=Europe/London:20240131T223000" in text
        assert "DTSTART;VALUE=DATE:20240331" in text
        assert "TRIGGER:-P0DT0H30M0S" in text
        assert r"LOCATION:B\,3\;5" in text
        assert "RRULE:FREQ=WEEKLY;INTERVAL=1;UNTIL=20240617T000000" in text
        assert "Hidden" not in text and "Secret" not in text
        assert path.read_text() == events
    if "ORG_SOURCE" in os.environ:
        actual = upstream(root, events, """
          (require 'ox-icalendar)
          (setq buffer-file-name (expand-file-name "meet.org" "~"))
          (let ((org-icalendar-timezone "Asia/Shanghai") (org-icalendar-alarm-time 15)
                (org-icalendar-exclude-tags '("noexport")) (org-export-use-babel nil) (org-icalendar-include-todo 'all))
            (princ (org-export-as 'icalendar)))""")
        a, b = canonical(actual), canonical(text)
        assert a == b, [(x, y) for x, y in zip(a, b) if x != y][:5]
        print("All nine component fields agree with GNU Org 9.8.13 (excluding product and creation time)")

    other = root / "other.org"
    other.write_text("* External\n<2026-01-17 Sat>\n")
    output.unlink()
    wide = "周五例会👩‍💻" * 30
    more = (f"* {wide}\n:PROPERTIES:\n:DESCRIPTION: A,B;C\\X\n:END:\n"
            "<2026-02-13 Fri 23:30-01:00 +2w>\n"
            "Example ~<2026-01-10 Sat>~ and =<2026-01-11 Sun>=\n"
            "#+begin_src sh\ntouch SENTINEL\n<2026-01-12 Mon>\n#+end_src\n"
            "* Ignore :private:\n<2027-04-01 Thu>\n")
    opts = profile + """
(set-default! 'org-agenda-files '("~/other.org" "~/meet.org"))
(set-default! 'org-icalendar-exclude-tags '("private"))
(set-default! 'org-icalendar-combined-agenda-file "~/combined.ics")
(set-default! 'org-icalendar-combined-name "团队")
"""
    with editor(path, more, opts) as (send, check):
        send(b"\x05Live" + export + b"c", b"Exported ")
        all_text = parse(root / "combined.ics")
        assert all_text.count("BEGIN:VEVENT") == 2, all_text
        assert "X-WR-CALNAME:团队" in all_text
        assert f"SUMMARY:{wide}Live" in all_text and "SUMMARY:External" in all_text
        assert "DTEND:20260214T010000" in all_text and r"DESCRIPTION:A\,B\;C\\X" in all_text
        assert path.read_text() == more and not (root / "SENTINEL").exists()
        if "ORG_SOURCE" in os.environ:
            file = json.dumps(str(root / "combined.ics"))
            summary = upstream(root, "", f"""
              (require 'icalendar)
              (with-temp-buffer
                (insert-file-contents {file})
                (with-current-buffer (icalendar--get-unfolded-buffer (current-buffer))
                  (goto-char (point-min))
                  (let* ((cal (car (icalendar--read-element nil nil)))
                         (events (icalendar--get-children cal 'VEVENT)))
                    (dolist (event events) (princ (icalendar--get-event-property event 'SUMMARY)) (terpri)))))""")
            assert set(summary.splitlines()) == {wide + "Live", "External"}, summary
            print("GNU iCalendar reader unfolded exported CJK and emoji content")
        send(export + b"a", b"Exported 2 calendars")
        local, external = parse(output), parse(root / "other.ics")
        assert all(x in all_text for x in re.findall(r"^UID:.*$", local + external, re.M))
        assert local.count("BEGIN:VEVENT") == external.count("BEGIN:VEVENT") == 1
        old = output.read_bytes()
        send(b"Modified" + export + b"a", b"Replace")
        send(b"yes\r", b"Replace")
        send(b"no\r", b"Cancelled")
        assert output.read_bytes() == old
        check(undo + undo, more)
    print("Unicode folds, live buffers, exclusions, combined UIDs and multi-target cancellation passed")

    today = date.today()
    selected = (f"* TODO Show :work:\n:PROPERTIES:\n:ID: visible\n:END:\n"
                f"<{today:%Y-%m-%d %a} 10:00> <{today:%Y-%m-%d %a} 11:00>\n"
                f"** Hide\n<{today:%Y-%m-%d %a} 14:30>\n")
    with editor(path, selected) as (send, check):
        send(b"\x03aa", b"Week")
        send(b"/Show\r", b"2 matches")
        send(b"\x18\x17~/selected.ics\r", b"Wrote agenda")
        text = parse(root / "selected.ics")
        assert "Hide" not in text and text.count("BEGIN:VEVENT") == 2
        assert text.count("BEGIN:VTODO") == 1 and "UID:TODO-visible" in text
        send(b"q", b"Cancelled")
    print("Filtered agenda exports each selected heading once without hidden descendants")

    output.unlink()
    duplicate = "* Task\n:PROPERTIES:\n:ID: shared\n:END:\n<2026-12-23 Wed>\n"
    with editor(path, duplicate * 2) as (send, check):
        send(export + b"f", b"Duplicate calendar UID")
        assert not output.exists()
    with editor(path, duplicate.replace(":ID: shared", ":TIMEZONE: X;ATTENDEE=bad")) as (send, check):
        send(export + b"f", b"Invalid TIMEZONE")
        assert not output.exists()
    with editor(path, "* Event\n<2027-01-02 Sat 09:30>\n* Ignore\n<2027-01-03 Sun>\n") as (send, check):
        send(b"\x03\x05\x13cf", b"Exported ")
        assert "SUMMARY:Event" in parse(output) and "Ignore" not in parse(output)
    print("Duplicate UIDs and parameter injection rejected, subtree export passed")
