# SPDX-License-Identifier: GPL-3.0-or-later
"""Pinned stopwatch edits, asynchronous expiry and countdown state."""
import os
from pathlib import Path
from tempfile import TemporaryDirectory
from editor_pty import editor, undo
from org_upstream import mx, reference_edits, upstream


x = b"\x03\x18"
start, stamp, item, pause, stop, countdown = [x + bytes([key]) for key in b"0.-,_;"]
prefix = b"\x15"
left = mx("org-timer-show-remaining-time")
adjust = mx("org-timer-change-times-in-region")
cases = [
    ("|text\n", item, "- 0:01:10 :: |text\n"),
    ("* Notes\n  ab|cd\n", item, "* Notes\n- 0:01:10 :: |abcd\n"),
    ("* Notes\n- 0:00:00 :: alpha|\n", item, "* Notes\n- 0:00:00 :: alpha\n- 0:01:10 :: |\n"),
    ("- 0:00:00 :: one|two\n", item, "- 0:00:00 :: one\n- 0:01:10 :: |two\n"),
    ("   + 0:00:00 :: top|\n   + 0:00:07 :: next\n", item,
     "   + 0:00:00 :: top\n   + 0:01:10 :: |\n   + 0:00:07 :: next\n"),
    ("* Text\nbody|", stamp, "* Text\nbody0:01:10 |"),
]
with TemporaryDirectory() as tmp:
    root = Path(tmp)
    path = root / "timer.org"
    if "ORG_SOURCE" in os.environ:
        got = reference_edits(root, [(raw, "(org-timer-item)" if keys == item else "(org-timer)")
                                    for raw, keys, expected in cases],
                              """(require 'org-timer)
                              (setq org-timer-start-time (seconds-to-time 10)
                                    org-timer-pause-time (seconds-to-time 80))""")
        assert got == [expected for _, _, expected in cases], got
    for raw, keys, expected in cases:
        extra = f"""(import (cf extensions))
          (define-interactive (place-point ctx) "Go to scalar offset"
            (ctx 'move {raw.index('|')} #f) "Ready")
          (define-interactive (where-point ctx) "Report point"
            (let-values (((p m) (ctx 'selection))) (format "Position ~a!" p)))"""
        with editor(path, raw.replace("|", ""), extra) as (send, check):
            send(mx("place-point") + prefix + start, b"Restart timer with offset")
            send(b"1:10\r" + pause, b"Timer paused at 0:01:10")
            send(keys + mx("where-point"), f"Position {expected.index('|')}!".encode())
            check(b"", expected.replace("|", ""))
            check(undo, raw.replace("|", ""))
    print("Six frozen stopwatch edits including exact point and undo passed")
    raw = "😀 0:00:01\n图 1:59:59\n2:59:58\n"
    for delta, result in [("", "😀 0:00:00\n图 1:59:58\n2:59:57\n"),
                          ("-2:00", "😀 -0:01:59\n图 1:57:59\n2:57:58\n")]:
        if "ORG_SOURCE" in os.environ:
            assert upstream(root, raw, f"""(require 'org-timer)
              (org-timer-change-times-in-region (point-min) (point-max) "{delta}")
              (princ (buffer-string))""") == result
        with editor(path, raw.replace("\n", "\r\n")) as (send, check):
            send(b"\x18h" + (adjust if delta else prefix * 2 + stamp), b"Time difference")
            check(delta.encode() + b"\r", result.replace("\n", "\r\n"))
            check(undo, raw.replace("\n", "\r\n"))
    # GNU's backward search can leave an old sign behind, e.g. --0:01:59.
    # Parse the complete signed field once and emit exactly one sign.
    signed = "😀 -0:00:01\n图 1:59:59\n+2:59:58\n"
    with editor(path, signed) as (send, check):
        check(b"\x18h" + adjust + b"\r", "😀 0:00:00\n图 2:00:00\n2:59:59\n")
        check(undo, signed)
        check(b"\x18h" + adjust + b"-2:00\r", "😀 -0:02:01\n图 1:57:59\n2:57:58\n")
    with editor(path, "- plain\n") as (send, check):
        send(item, b"This is not a timer list")
        send(start + countdown, b"Relative timer is running")
        send(prefix + pause, b"Timer stopped")
        send(pause, b"No timer is running")
    print("Signed recalibration, CRLF, non-timer list and stop guards passed")
    task = "* TODO Tea\n:PROPERTIES:\n:Effort: 0:03\n:END:\n"
    settings = """(import (cf extensions)) (set-default! 'org-timer-default-timer "0:00:02")"""
    with editor(path, task, settings) as (send, check):
        send(countdown, b"Countdown set to 0:03:00")
        send(pause + left, b"3 minute(s) 0 seconds")
        send(start, b"Countdown timer is running")
        send(b"\x1b1" + countdown, b"Replace current timer")
        send(b"no\r", b"Kept current timer")
        send(stop, b"Timer stopped")
        send(b"\x03at", b"Open tasks")
        send(countdown, b"Countdown set to 0:03:00")
        send(stop, b"Timer stopped")
        send(b"q", b"Cancelled")
        send(prefix * 3 + countdown, b"Countdown minutes")
        send(b"0:00:02\r" + pause, b"Timer paused at 0:00:02")
        send(pause, b"Timer continues at 0:00:02")
        send(b"", b"Tea: time out")
        send(left, b"No timer set")
        assert path.read_text() == task
    with editor(path, "notes\n", settings) as (send, check):
        send(prefix + countdown, b"Countdown set to 0:00:02")
        send(prefix * 2 + countdown, b"Countdown set to 0:00:02")
        send(stop, b"Timer stopped")
    print("Countdown Effort, Agenda, replacement guard, pause, resume and idle expiry passed")
