# SPDX-License-Identifier: GPL-3.0-or-later
"""Default templates and declarative capture profiles, including abort."""
from datetime import date
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, cancel, save, undo

capture, finish, abort = b"\x03c", b"\x03\x03", b"\x03\x0b"
mx, top = b"\x1bx", b"\x1b<"

with TemporaryDirectory() as tmp:
    root = Path(tmp)
    path = root / "tasks.org"
    now = date.today()
    with editor(path, "* Existing") as (send, check):
        send(capture, b"[t]Task")
        send(b"t", b"C-c C-c finish")
        assert path.read_text() == "* Existing"
        check("写书".encode() + finish, "* Existing\n* TODO 写书\n")
        send(mx + b"org-capture\rn", b"C-c C-k abort")
        send(b"Discard this" + abort, b"Type yes")
        check(b"yes\r", "* Existing\n* TODO 写书\n")
        send(capture + b"d", b"Due (today")
        check(b"2026-03-04\rPlan" + finish,
              "* Existing\n* TODO 写书\n* TODO Plan\nDEADLINE: <2026-03-04 Wed>\n")
        send(capture + b"j", b"C-c C-c finish")
        send(b"journal" + finish + save, b"Saved")
        sent = path.read_text()
        assert f"* {now.year}\n** {now:%Y-%m %B}\n*** {now:%Y-%m-%d %A}\n**** " in sent
        send(capture + b"jsecond" + finish + save, b"Saved")
        assert path.read_text().count(f"*** {now:%Y-%m-%d %A}") == 1
        assert path.read_text().endswith(" second\n")
        send(capture + cancel, b"Cancelled")
    with editor(path, "#+TODO: WAITING NEXT | DONE\n", size=(12, 46)) as (send, check):
        send(capture, b"Org capture [t]Task")
        send(b"", b"[l]Link")
        check(b"tRead" + finish, "#+TODO: WAITING NEXT | DONE\n* WAITING Read\n")
        send(capture + b"e", b"When (today")
        check(b"2026-03-04 16:15\rMeet" + finish,
              "#+TODO: WAITING NEXT | DONE\n* WAITING Read\n* Meet\n<2026-03-04 Wed 16:15>\n")
    inbox = root / "inbox.org"
    with editor(root / "notes.txt", "hello %U") as (send, check):
        send(capture + b"t", b"C-c C-c finish")
        assert not inbox.exists()
        check(b"Call" + finish, "* TODO Call\n", inbox)
    with editor(root / "notes.txt", "hello %U") as (send, check):
        send(b"\x00\x05\x03acn", b"C-c C-c finish")
        send(b"Quoted" + finish + save, b"Saved")
        assert inbox.read_text().endswith("\nhello %U\n")
    extra = r'''
      (import (cf extensions))
      (set-default! 'org-capture-templates
        '(("b" "Book" entry (file+olp "~/reading.org" "Shelf" "Books")
           "* TODO %^{Author|Unknown} %?\n%i\n%f %<%Y> 100%%")
          ("i" "Task" checkitem (file+headline "~/reading.org" "Books") "%?")
          ("n" "Idea" entry current "* %^{Idea}" :immediate-finish #t)))
    '''
    reading = root / "reading.org"
    reading.write_bytes(b"* Shelf\r\n** Books\r\n** Other\r\n")
    with editor(root / "source.txt", "a%U", extra) as (send, check):
        send(b"\x00\x05" + mx + b"org-capture\rb", b"Author [Unknown]")
        sent = f"* Shelf\r\n** Books\r\n*** TODO Unknown Read\r\na%U\r\nsource.txt {now.year} 100%\r\n"
        check(b"\rRead" + finish, sent + "** Other\r\n", reading)
        items = sent.replace("*** TODO", "- [ ] Collect\r\n*** TODO") + "** Other\r\n"
        check(capture + b"iCollect" + finish, items, reading)
        check(capture + b"nidea\r", items + "* idea\r\n", reading)
        check(undo, items, reading)
    groups = r'''
      (import (cf extensions))
      (set-default! 'org-capture-templates
        '(("p" "Projects")
          ("q" "Quarter" entry (file+datetree current) "* %?" :tree-type (quarter month))
          ("m" "Meeting" entry current "* %^{When}t %^{Name} %\\1 %\\*1" :immediate-finish #t)
          ("pt" "Ticket" entry (file+headline current "Work")
           "* %^{Project|Blue|Green} %?\nProject: %\\1" :prepend #t :empty-lines-after 1)))
    '''
    with editor(path, "", groups) as (send, check):
        send(capture + b"m", b"When (today")
        check(b"2026-03-04\rAlex\r", "* <2026-03-04 Wed> Alex Alex <2026-03-04 Wed>\n")
    with editor(path, "#+STARTUP: odd\n* Work\n", groups) as (send, check):
        send(capture + b"pt", b"Blue")
        check(b"green\rRead" + finish, "#+STARTUP: odd\n* Work\n*** Green Read\nProject: Green\n\n")
    with editor(path, "", groups) as (send, check):
        prefix = f"* {now.year}-Q{1 + (now.month - 1) // 3}\n** {now:%Y-%m %B}\n"
        check(capture + b"qPlan" + finish, prefix + "*** Plan\n")
        check(capture + b"qReview" + finish, prefix + "*** Plan\n*** Review\n")
    before = "#+TODO: NEXT | DONE\n* NEXT [#A] Work :tag:\n:PROPERTIES:\n:ID: w\n:END:\nIntro\n"
    with editor(path, before + "** Old\n", groups) as (send, check):
        send(capture + b"p", b"Projects [t]Ticket")
        send(b"t", b"Blue")
        check(b"green\rRead" + finish, before + "** Green Read\nProject: Green\n\n** Old\n")
    print("Org capture, custom prompts, selection, dates, target paths and abort passed")
