# SPDX-License-Identifier: GPL-3.0-or-later
"""Single keys, priority scales and native motion share the same command path."""
import os
from pathlib import Path
from tempfile import TemporaryDirectory
from editor_pty import editor, undo
from org_upstream import mx, reference_edits

enabled = "(import (cf extensions))(set-default! 'org-use-speed-commands #t)\n"
up, down = mx("org-priority-up"), mx("org-priority-down")
cases = [
    ("", "TODO Hello", "up", "TODO [#B] Hello"),
    ("", "[#A] 你好", "up", "你好"),
    ("", "[#A] Hello", "down", "[#B] Hello"),
    ("", "[#C] Hello", "down", "Hello"),
    ("A H D", "[#E] Hello", "down", "[#F] Hello"),
    ("A H D", "Hello", "up", "[#D] Hello"),
    ("A H D", "[#H] END", "down", "END"),
    ("0 63 19", "TODO Hi", "up", "TODO [#19] Hi"),
    ("0 63 19", "TODO [#10] Hi", "up", "TODO [#9] Hi"),
    ("0 63 19", "TODO [#9] Hi", "down", "TODO [#10] Hi"),
    ("0 64 32", "[#63] Hi", "down", "[#64] Hi"),
    ("0 64 32", "[#64] Hi", "down", "Hi"),
    ("0 64 32", "DONE [#0] Hi", "up", "DONE Hi"),
]
with TemporaryDirectory() as td:
    root = Path(td)
    path = root/"speed.org"
    refs, results = [], []
    for limits, before, op, expected in cases:
        head = ("#+PRIORITIES: " + limits + "\n") if limits else ""
        refs.append((head+"|* "+before+"\n", f"(org-priority-{op})"))
        results.append(head+"|* "+expected+"\n")
        with editor(path, head+"* "+before+"\n") as (send, check):
            check((b"\x0e" if limits else b"") + (up if op == "up" else down),
                  head + "* "+expected+"\n")
    if "ORG_SOURCE" in os.environ:
        gnu = reference_edits(root, refs, "(setq this-command 'org-priority-up last-command 'self-insert-command)")
        assert gnu == results, list(zip(gnu, results))
    print("13 GNU Org 9.8.13 priority transitions passed")

    with editor(path,"* Hello\n") as (send,check):
        check(b"t","t* Hello\n")
    with editor(path,"* Hello\n",enabled) as (send,check):
        check(b"t","* TODO Hello\n")
        check(undo+b"\x11t","t* Hello\n")
        check(undo+b"\x1b[200~nt13\x1b[201~","nt13* Hello\n")
        check(undo+b"\x05nt","* Hellont\n")
    raw = "* One\n** Child\n* Two\n"
    with editor(path,raw,enabled) as (send,check):
        check(b"n1",raw.replace("Child","[#A] Child"))
        check(b"u3",raw.replace("Child","[#A] Child").replace("One","[#C] One"))
        check(b"0f2",raw.replace("Child","[#A] Child").replace("Two","[#B] Two"))
        check(b"bW15\r",raw.replace("Child","[#A] Child").replace("Two","[#B] Two")
              .replace("One\n","One\n:PROPERTIES:\n:APPT_WARNTIME: 15\n:END:\n"))
    with editor(path,raw,enabled+"(set-default! 'org-speed-commands '((\"z\" . org-todo) (\"t\" . #f)))") as (send,check):
        check(b"z",raw.replace("One","TODO One"))
        check(undo+b"\x1b<t","t"+raw)
    with editor(path,"* Title\n* Second\n* Third\n",enabled) as (send,check):
        check(b"\x18(n1\x18)\x18e","* Title\n* [#A] Second\n* [#A] Third\n")
    with editor(path,"* Title\n",enabled) as (send,check):
        check(b"?org-priority-set-highest\r","* [#A] Title\n")
        send(mx("org-priority-show"),b"Priority is 2000")
        send(mx("org-version"),b"9.8.13")
    with editor(path,"* One\n",enabled+"(set-default! 'org-priority-start-cycle-with-default #f)") as (send,check):
        check(up+up+up,"* [#C] One\n")
        check(undo,"* One\n")
        check(undo,"* [#A] One\n")
    head = "#+PRIORITIES: 0 64 20\r\n"
    with editor(path,head+"* TODO Hello\r\n",enabled) as (send,check):
        check(b"\x0e,10\r",head+"* TODO [#10] Hello\r\n")
        send(mx("org-show-priority"),b"Priority is 54000")
        send(b",65\r",b"Choose 0 through 64")
        check(b"3",head+"* TODO [#64] Hello\r\n")
        check(b"1",head+"* TODO [#0] Hello\r\n")
    with editor(path,head+"* Parent\r\n** [#12] X\r\n** [#2] Z\r\n** [#10] Y\r\n",enabled) as (send,check):
        check(b"\x0e^p",head+"* Parent\r\n** [#2] Z\r\n** [#10] Y\r\n** [#12] X\r\n")
    print("Opt-in speed keys, overrides, coalesced input, paste, macros, picker, scores and numeric sorting passed")
