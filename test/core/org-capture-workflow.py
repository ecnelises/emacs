# SPDX-License-Identifier: GPL-3.0-or-later
"""Default templates and declarative capture profiles, including abort."""
from datetime import date
import os
from org_upstream import upstream
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, cancel, save, undo

capture, finish, abort = b"\x03c", b"\x03\x03", b"\x03\x0b"
mx, top = b"\x1bx", b"\x1b<"

with TemporaryDirectory() as tmp:
    root = Path(tmp)
    path = root / "tasks.org"
    now = date.today()
    # Normal capture edits a narrowed, live indirect view. New context
    # such as generated parent headings stays outside the accessible text.
    hidden = "* PRIVATE PREVIOUS\n* Inbox\n* PRIVATE NEXT\n"
    # With enough room the source stays above a focused editing pane.
    # The destination itself must not replace the source on a file switch.
    other = b"\x18o"
    separate = root / "source.txt"
    with editor(separate, "Original document", size=(30, 100)) as (send, check):
        screen = send(mx + b"org-capture\rt", b"Editing capture")
        assert b"Original document" in screen and b"CAPTURE-inbox.org" in screen
        send(b"Below" + other, b"Other pane")
        send(other + finish, b"Capture finished")
        assert (root / "inbox.org").read_text() == "* TODO Below\n"
        send(other, b"Split first")
        check(b"!", "!Original document")
    (root / "inbox.org").unlink()
    one = "(import (cf extensions)) (set-default! 'org-capture-split-window #f)"
    with editor(path, hidden, one, size=(30, 100)) as (send, check):
        send(capture + b"t", b"Editing capture")
        send(other, b"Split first")
        send(abort, b"Capture aborted")
        check(b"!", "!" + hidden)

    with editor(path, hidden) as (send, check):
        screen = send(capture + b"t", b"Editing capture")
        assert b"TODO" in screen and b"PRIVATE" not in screen, screen[-900:]
        send(b"\x1b<!" + abort, b"Discard")
        send(b"yes\r", b"Capture aborted")
        check(b"x", "x" + hidden)

    with editor(path, hidden) as (send, check):
        send(capture + b"t", b"Editing capture")
        # The unsaved text is already visible in the base, which has
        # independent point, normal Org bindings and no restriction.
        draft = "实时中😀".encode()
        screen = send(draft + mx + b"switch-to-buffer-base\r" + capture + b"t",
                      b"Finish this capture")
        assert draft in screen.split(b"PRIVATE NEXT")[-1] and b"PRIVATE NEXT" in screen
        assert path.read_text() == hidden
        send(b"\x18bCAPTURE-tasks.org\r!" + finish, b"Capture finished")
        assert path.read_text() == hidden + "* TODO 实时中😀!\n"
        check(b"x", "x" + hidden + "* TODO 实时中😀!\n")

    # A reload recreates the command registry while a capture is live.
    # Its minor mode and guards must survive in this buffer alone.
    reload_init = b"\x03,R"
    with editor(path, hidden) as (send, check):
        send(capture + b"tBefore" + reload_init, b"Reloaded")
        send(b" after" + finish, b"Capture finished")
        saved = hidden + "* TODO Before after\n"
        assert path.read_text() == saved
        send(capture + b"t" + reload_init, b"Reloaded")
        send(abort, b"Capture aborted")
        send(b"\x03oQuick" + reload_init, b"Reloaded")
        send(b"\r", b"Task added")
        check(b"", saved + "* TODO Quick\n")

    # Clones share edits but only the capture view owns the session.
    with editor(path, hidden) as (send, check):
        send(capture + b"tFrom clone\x184c", b"tasks.org<2>")
        send(finish, b"DONE")
        send(b"\x18o" + finish, b"Capture finished")
        assert path.read_text() == hidden + "* DONE From clone\n"

    # A narrowed target keeps its own restriction and point. Capture can
    # insert and remove text outside it without widening the caller.
    narrow = b"\x0e" + mx + b"org-narrow-to-subtree\r"
    source = "* One\n* Work\n正文\n* End\n"
    with editor(path, source) as (send, check):
        send(narrow, b"Buffer narrowed")
        send(b"\x0e" + capture + b"t", b"Editing capture")
        send(b"Discard" + abort, b"Type yes")
        restored = send(b"yes\r", b"Capture aborted")
        assert b"Narrow" in restored and path.read_text() == source
        send(capture + b"tKeep" + finish, b"Capture finished")
        saved = source + "* TODO Keep\n"
        assert path.read_text() == saved
        check(b"!" + top + b"=", saved.replace("* Work\n正文", "=* Work\n!正文"))
    with editor(path, source) as (send, check):
        send(narrow + capture + b"tOutside\x15" + finish, b"Capture finished")
        check(b"!", source + "!* TODO Outside\n")
    with editor(path, source) as (send, check):
        send(narrow + b"\x05\x1b0" + capture + b"tLocal", b"Editing capture")
        send(b"\x03\x17", b"Widen the target buffer")
        send(finish, b"Capture finished")
        assert path.read_text() == source.replace("* Work\n", "* Work\n* TODO Local\n")
    with editor(path, source) as (send, check):
        send(b"\x0e\x03\x18b", b"tasks.org::Work")
        send(b"\x18o" + capture + b"tOther" + finish, b"Capture finished")
        check(top + b"=", source.replace("* Work", "=* Work") + "* TODO Other\n")

    # A widened or explicitly unrestricted view still shares the same
    # base. Default captures hide existing text and generated parents.
    views = r'''
      (import (cf extensions))
      (set-default! 'org-capture-templates
        '(("a" "Add" entry (file+olp current "Inbox" "New") "* %?"
           :empty-lines-before 1 :empty-lines-after 1)
          ("i" "Between" entry (file+headline current "Inbox") "* TODO %?")
          ("b" "Before" entry current "* TODO %?" :prepend #t)
          ("p" "Plain" plain (file+headline current "Inbox") "%?")
          ("h" "Body" entry (file+headline current "Inbox") "* Title\n%?")
          ("w" "Text" plain (file+headline current "Inbox") "Text\n%?")
          ("r" "Review" entry (file+headline current "Inbox") "* Fixed")
          ("e" "End" entry current "* Note\n%?")
          ("z" "Empty" plain current "%?")
          ("l" "List" item current "%?")
          ("d" "First" plain current "%?" :prepend #t)
          ("u" "Full" entry current "* TODO %?" :unnarrowed #t)
          ("s" "Unsaved" entry current "* TODO %?" :no-save #t)
          ("j" "Jump" entry current "* TODO %?" :jump-to-captured #t)
          ("f" "Fast" entry (file "~/fast.org") "* Task" :immediate-finish #t)))
    '''
    with editor(path, source, views) as (send, check):
        send(narrow + b"\x0e" + capture + b"bBefore" + finish, b"Capture finished")
        check(b"!" + top + b"=", "* TODO Before\n" + source.replace("* Work\n正文", "=* Work\n!正文"))
    # File targets include all headings. A bare %? shows only a caret.
    catalog = "#+TITLE: List\n\n* One\nBody\n** Child\n* End\nText\n"
    for key, expected in [(b"z", catalog + "写😀!\n"), (b"l", catalog + "- 写😀!\n"),
                          (b"d", "写😀!\n" + catalog)]:
        with editor(path, catalog, views, size=(30, 100)) as (send, check):
            screen = send(capture + key, b"Editing capture")
            assert b"CAPTURE-tasks.org" in screen and b"Narrow" in screen
            send(abort, b"Capture aborted")
            assert path.read_text() == catalog
            send(capture + key, b"Editing capture")
            send("写😀".encode() + b"\x1b>!" + finish, b"Capture finished")
            assert path.read_text() == expected, path.read_text()
    with editor(path, hidden, views) as (send, check):
        check(capture + b"r" + b"\x06"*3 + b"New " + finish,
              hidden.replace("* PRIVATE NEXT", "** New Fixed\n* PRIVATE NEXT"))
    with editor(path, "* One\r\n", views) as (send, check):
        send(capture + b"e" + "正文😀".encode() + finish, b"Capture finished")
        assert path.read_bytes() == "* One\r\n* Note\r\n正文😀\r\n".encode()
    # The final newline protects the following heading. For a bare %?
    # the accessible interval is initially empty and grows as we type.
    for key, prefix in [(b"i", "** TODO "), (b"p", ""), (b"h", "** Title\n"), (b"w", "Text\n")]:
        with editor(path, hidden, views) as (send, check):
            screen = send(capture + key, b"Editing capture")
            assert b"Narrow" in screen and b"PRIVATE" not in screen
            send("写😀".encode() + b"\x1b>!" + finish, b"Capture finished")
            expected = hidden.replace("* PRIVATE NEXT", prefix + "写😀!\n* PRIVATE NEXT")
            assert path.read_text() == expected, path.read_text()
            send(capture + key, b"Editing capture")
            send(abort, b"Capture aborted")
            check(b"!", "!" + expected)
    with editor(path, hidden, views) as (send, check):
        screen = send(capture + b"a", b"Editing capture")
        assert b"CAPTURE-tasks.org" in screen and b"Narrow" in screen
        assert b"PRIVATE" not in screen and b"** New" not in screen
        # M-< addresses the start of the entry. Move to the end of the
        # first line and commit without any explicit save.
        send(top + b"\x05" + "中文😀".encode() + finish, b"Capture finished")
        entry = hidden.replace("* PRIVATE NEXT", "** New\n\n*** 中文😀\n\n* PRIVATE NEXT")
        assert path.read_text() == entry, path.read_text()
        send(capture + b"a", b"Editing capture")
        full = send(b"\x18nw", b"Widened")
        assert b"PRIVATE" in full, full[-600:]
        send(abort, b"Capture aborted")
        check(b"x", "x" + entry)
    with editor(path, hidden, views) as (send, check):
        send(capture + b"u", b"Editing capture")
        send(top + b"X" + abort, b"Buffer changed outside capture")
        send(finish, b"Capture released")
        check(b"", "X" + hidden + "* TODO \n")
    with editor(path, hidden, views) as (send, check):
        send(capture + b"sLater" + finish, b"unsaved changes")
        assert path.read_text() == hidden
        check(b"", hidden + "* TODO Later\n")
        send(capture + b"jJump" + finish, b"Capture finished")
        check(b"!", hidden + "* TODO Later\n!* TODO Jump\n")
    with editor(path, hidden, views) as (send, check):
        send(b"X" + capture + b"jDraft" + finish, b"unsaved changes")
        assert path.read_text() == hidden
        check(b"", "X" + hidden + "* TODO Draft\n")
        send(top + capture + b"f", b"Capture finished")
        assert (root / "fast.org").read_text() == "* Task\n"
        check(b"!", "!X" + hidden + "* TODO Draft\n")
    with editor(path, hidden) as (send, check):
        send(capture + b"t", b"Editing capture")
        path.write_text("Changed elsewhere\n")
        send(b"Local" + finish, b"File changed on disk")
        send(abort, b"Discard")
        send(b"yes\r", b"Capture aborted")
        assert path.read_text() == "Changed elsewhere\n"
    with editor(path, hidden) as (send, check):
        send(b"\x18\x11" + capture + b"t", b"read-only (C-x C-q")
        check(b"\x18\x11X", "X" + hidden)
    print("Narrowed capture, Unicode, gaps, widening, saving, conflicts and return passed")

    with editor(path, "* TODO existing\n") as (send, check):
        send(b"\x03at", b"Open tasks")
        send(capture, b"[t]Task")
        send(cancel, b"Cancelled")
        send(mx + b"org-capture\r", b"[t]Task")
        send(b"t", b"C-c C-c finish")
        send(abort, b"Capture aborted")
        assert path.read_text() == "* TODO existing\n"
        # The Agenda's own k command must keep the page alive too.
        send(b"kt", b"Editing capture")
        restored = send(abort, b"Capture aborted")
        assert b"*Org Agenda*" in restored
        send(b"ktOn agenda" + finish, b"Capture finished")
        assert (root / "inbox.org").read_text() == "* TODO On agenda\n"
        check(b"q!", "!* TODO existing\n")
    (root / "inbox.org").unlink()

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
    # Closing the only origin while capturing must leave a successful
    # write selected, rather than failing a stale window restoration.
    with editor(root / "closed.txt", "untouched") as (send, check):
        send(capture + b"t", b"Editing capture")
        send(b"\x18bclosed.txt\r\x18k", b"Buffer closed")
        send(b"Closed" + finish, b"Capture finished")
        assert (root / "inbox.org").read_text() == "* TODO Closed\n"
    (root / "inbox.org").unlink()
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
        send(b"\rRead" + finish, b"Capture finished")
        assert reading.read_bytes() == (sent + "** Other\r\n").encode()
        # The source and its active region are restored. C-c c copies
        # the selection in the terminal, so use M-x for this second note.
        items = sent.replace("*** TODO", "- [ ] Collect!\r\n*** TODO") + "** Other\r\n"
        check(mx + b"org-capture\riCollect\x1b>!\x15" + finish, items, reading)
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

    extension = r"""
      (import (cf extensions))
      (define (custom-path date)
        (list (list (format "Day ~2,'0d" (date-day date))
                    (lambda (x y)
                      (and (= (string-length x) 6) (cond ((string=? x y) 0)
                                                        ((string<? x y) -1) (else 1)))))))
      (set-default! 'org-capture-templates
        (list
          (list "a" "Specific date" 'entry '(file+olp+datetree current "Log") "* %U %?"
                ':time-prompt #t ':tree-type 'day)
          (list "c" "Custom date" 'entry (lambda () '(file+datetree current)) (lambda () "* %?")
                ':time-prompt #t ':tree-type custom-path)
          (list "h" "By position" 'entry (list 'file+function 'current (lambda (s) 0)) "* %?")
          (list "o" "By function" 'entry (list 'function (lambda () '(file+olp current "Other"))) "* %?")
          '("r" "By pattern" entry (file+regexp current "Inb.x") "* %?")
          '("x" "Not found" plain (file+regexp current "Missing") "%?")
          '("t" "Table" table-line (file+headline current "Table") "%?" :table-line-pos "II-1")
          '("b" "No table" table-line (file+headline current "Empty") "%?")))
    """
    before = "* Log\n** 2025\n** 2027\n* Later\n"
    with editor(path, before, extension) as (send, check):
        send(capture+b"a", b"Capture date")
        expected = before.replace("** 2027",
            "** 2026\n*** 2026-03 March\n**** 2026-03-04 Wednesday\n***** [2026-03-04 Wed 09:30] Read\n** 2027")
        check(b"2026-03-04 09:30\rRead"+finish, expected)
        earlier = expected.replace("**** 2026-03-04",
            "**** 2026-03-02 Monday\n***** [2026-03-02 Mon 09:00] Write\n**** 2026-03-04")
        check(capture+b"a2026-03-02 09:00\rWrite"+finish, earlier)
    before = "* Day 02\n* Day 06\n"
    with editor(path, before, extension) as (send, check):
        check(capture+b"c2026-04-03\rMeet"+finish,
              "* Day 02\n* Day 03\n** Meet\n* Day 06\n")
    before = "* First\n* Inbox\n* Other\n"
    with editor(path, before, extension) as (send, check):
        send(capture+b"x", b"target regexp not found")
        here = before.replace("* Inbox", "** First child\n* Inbox")
        check(capture+b"hFirst child"+finish, here)
        more = here.replace("* Other", "** Second child\n* Other")
        check(capture+b"rSecond child"+finish, more)
        check(capture+b"oThird"+finish, more+"** Third\n")
    before = "* Table\n| Name |\n|------|\n| One |\n|------|\n| End |\n* Empty\n"
    with editor(path, before, extension) as (send, check):
        here = before.replace("| One |", "| One |\n| Two |")
        check(capture+b"tTwo"+finish, here)
        check(capture+b"bThree"+finish, here+"|   |\n|---|\n| Three |\n")
    print("Chronological date trees, Scheme targets and templates, regexps and table positions passed")

    settings = r"""
      (import (cf extensions))
      (set-default! 'org-capture-templates
        '(("i" "Inbox" entry (file+headline current "Inbox") "* %i%?")
          ("a" "Ask" entry (file+headline current "Inbox") "* %^{Do not ask} %?")
          ("m" "Make" entry (file+olp current "Work" "Today") "* %?")
          ("p" "Plain" plain (file+regexp current "keyword") "%?")
          ("s" "Store" entry default "* %i" :immediate-finish #t)
          ("h" "Here" entry here "* Here %?")
          ("w" "ID" entry (id "xyz") "* ID %?")
          ("c" "Clock" entry (clock) "* Task %?")))
    """
    initial = "* Work\n* Inbox\n* Other\n"
    last = mx+b"org-capture-goto-last-stored\r"
    goto = mx+b"org-capture-goto-target\r"
    string = mx+b"org-capture-string\r"
    refile = b"\x03\x17"
    # An explicit target visit widens the destination. A jump back to a
    # stored note preserves narrowing if the note is already accessible.
    with editor(path, initial, settings) as (send, check):
        send(capture + b"iKeep" + finish, b"Capture finished")
        send(narrow, b"Buffer narrowed")
        send(last, b"Last capture")
        check(b"!" + top + b"=", "* Work\n=* Inbox\n!** Keep\n* Other\n")
    with editor(path, initial, settings) as (send, check):
        send(narrow + capture + b"s", b"Capture finished")
        send(b"\x15\x15" + capture, b"Last capture")
        check(b"!" + top + b"=", "=" + initial + "!* \n")
    with editor(path, initial, settings) as (send, check):
        send(narrow + goto + b"m", b"Capture target")
        check(b"!" + top + b"=", "=* Work\n!** Today\n* Inbox\n* Other\n")
    with editor(path, initial, settings) as (send, check):
        check(string+"中文 %U".encode()+b"\ri!"+finish,
              "* Work\n* Inbox\n** 中文 %U!\n* Other\n")
        check(top+b"0"+b"\x15\x15"+capture+b"\x05+",
              "0* Work\n* Inbox\n** 中文 %U!+\n* Other\n")
        check(undo+undo, "* Work\n* Inbox\n** 中文 %U!\n* Other\n")
        check(top+last+b"\x05X", "* Work\n* Inbox\n** 中文 %U!X\n* Other\n")
    with editor(path, initial, settings) as (send, check):
        check(top+b"\x15"+capture+b"a\x05X", "* Work\n* InboxX\n* Other\n")
        check(undo+goto+b"m\x05!", "* Work\n** Today!\n* Inbox\n* Other\n")
    with editor(path, "* Work\nkeyword value\n", settings) as (send, check):
        check(goto+b"p!", "* Work\nkeyword! value\n")
    with editor(path, initial, settings) as (send, check):
        check(string+b"fast\rs"+top+last+b"\x05!", initial+"* fast!\n")
        check(top+capture+b"iDraft"+abort+b"yes\r"+top+last+b"\x05?", initial+"* fast!?\n")
    with editor(path, initial, settings) as (send, check):
        send(capture+b"iCapture"+refile, b"Refile under")
        send(cancel, b"Cancelled")
        check(refile+b"Work\r"+last+b"\x05!", "* Work\n** Capture!\n* Inbox\n* Other\n")
        send(abort, b"Showing branches")
    with editor(path, "* Work\n** Child\nbody\n* End\n", settings) as (send, check):
        check(b"\x0e\x05"+b"\x1b0"+capture+b"iLocal"+finish,
              "* Work\n** Child\n** Local\nbody\n* End\n")
        check(top+capture+b"hStart"+finish, "* Here Start\n* Work\n** Child\n** Local\nbody\n* End\n")
    with editor(path, "* Job\n:PROPERTIES:\n:ID: xyz\n:END:\n* End\n", settings) as (send, check):
        check(capture+b"wLink"+finish, "* Job\n:PROPERTIES:\n:ID: xyz\n:END:\n** ID Link\n* End\n")
        send(top+mx+b"org-clock-in\r", b"Clock started")
        send(capture+b"cRunning"+finish+save, b"Saved")
        assert path.read_text().endswith("** ID Link\n** Task Running\n* End\n")
        send(mx+b"org-clock-cancel\r"+save, b"Saved")
    with editor(path, "* Test\nkeyword\n", settings) as (send, check):
        send(capture+b"pText"+refile, b"Only entry templates")
        check(abort+b"yes\r", "* Test\nkeyword\n")
    print("Capture destinations, at point, string, clock, ID, cancel and tracked refiles passed")

    folder = root / "org"
    folder.mkdir()
    peer = folder / "peer.org"
    peer.write_bytes(b"* Dest\r\n** Existing\r\n")
    with editor(path, initial, settings) as (send, check):
        send(capture+b"iMove\x15"+refile+b"Dest\r", b"Refiled to")
        check(b"", initial)
        check(last+b"!", "* Dest\r\n** Existing\r\n!** Move\r\n", peer)
    peer.write_text("* External\n:PROPERTIES:\n:ID: xyz\n:END:\n")
    with editor(path, initial, settings) as (send, check):
        check(capture+b"wLink"+finish, "* External\n:PROPERTIES:\n:ID: xyz\n:END:\n** ID Link\n", peer)
        assert path.read_text() == initial
    with editor(path, initial, settings) as (send, check):
        send(capture+b"iText\x18nw"+top+b"X"+abort, b"Buffer changed outside capture")
        send(mx+b"org-capture-finalize\r", b"Capture released")
        check(b"", "X* Work\n* Inbox\n** Text\n* Other\n")

    def mark(s, position):
        return s[:position]+"!"+s[position:]

    entry = "* Work\n* Inbox\n** 中文\n* Other\n"
    stored = entry+"* Fast\n"
    with editor(path, initial, settings) as (send, check):
        check(string+"中文".encode()+b"\ri"+finish+last+b"!", mark(entry, 15))
        check(undo+goto+b"i!", mark(entry, 7))
        check(undo+string+b"Fast\rs"+last+b"!", mark(stored, 29))
    at_point = "* Work\n** Child\nbody\n* End\n"
    for pos, expected, offset in [
        (15, "* Work\n** Child\n** Local\nbody\n* End\n", 16),
        (11, "* Work\n** C\n** Local\nhild\nbody\n* End\n", 12),
        (18, "* Work\n** Child\nbo\n** Local\ndy\n* End\n", 19),
        (16, "* Work\n** Child\n** Local\nbody\n* End\n", 16),
    ]:
        with editor(path, at_point, settings) as (send, check):
            check(b"\x06"*pos+b"\x1b0"+capture+b"iLocal"+finish+last+b"!", mark(expected, offset))
    if "ORG_SOURCE" in os.environ:
        active = r"""(require 'org-capture)
(let* ((file (make-temp-file "capture" nil ".org" "* Before\n* Inbox\n* After\n"))
       (org-capture-templates
         (list (list "i" "Between" 'entry (list 'file+headline file "Inbox") "* TODO %?")
               (list "p" "Plain" 'plain (list 'file+headline file "Inbox") "%?")
               (list "h" "Body" 'entry (list 'file+headline file "Inbox") "* Title\n%?")
               (list "w" "Text" 'plain (list 'file+headline file "Inbox") "Text\n%?")
               (list "r" "Review" 'entry (list 'file+headline file "Inbox") "* Fixed")
               (list "z" "Empty" 'plain (list 'file file) "%?")
               (list "l" "List" 'item (list 'file file) "%?")
               (list "d" "First" 'plain (list 'file file) "%?" :prepend t)
               (list "t" "Task" 'entry (list 'file file) "* TODO %?")))
       (org-adapt-indentation nil)
       (org-blank-before-new-entry '((heading . nil)))
       (org-capture-bookmark nil))
  (unwind-protect
      (dolist (key '("i" "p" "t" "z" "l" "d" "h" "w" "r"))
        (org-capture nil key)
        (unless (and (= 2 (count-windows)) (buffer-base-buffer) (buffer-narrowed-p) org-capture-mode)
          (error "Missing indirect capture view"))
        (princ (format "%d:%d[%s]\n" (1- (point-min)) (- (point) (point-min))
                       (buffer-substring-no-properties (point-min) (point-max))))
        (org-capture-kill))
    (delete-file file)))"""
        assert upstream(root, "", active) == (
            "17:8[** TODO ]\n17:0[]\n25:7[* TODO \n]\n25:0[]\n25:2[- ]\n0:0[]\n"
            "17:9[** Title\n]\n17:5[Text\n]\n17:0[** Fixed]\n")
        reference = r"""(require 'org-capture)
(let* ((file (make-temp-file "capture" nil ".org" "* Work\n* Inbox\n* Other\n"))
       (org-capture-templates
         (list (list "i" "Inbox" 'entry (list 'file+headline file "Inbox") "* %i%?" :immediate-finish t)
               (list "s" "Store" 'entry (list 'file file) "* %i" :immediate-finish t)))
       (org-log-done nil)
       (org-adapt-indentation nil)
       (org-blank-before-new-entry '((heading . nil)))
       (org-capture-bookmark nil))
  (unwind-protect
      (progn
        (org-capture-string "中文" "i")
        (org-capture-goto-last-stored)
        (princ (format "%d\n%s" (1- (point)) (buffer-string)))
        (org-narrow-to-subtree)
        (org-capture-goto-last-stored)
        (unless (buffer-narrowed-p) (error "Unexpected widening"))
        (org-capture-goto-target "i")
        (when (buffer-narrowed-p) (error "Target still narrowed"))
        (princ (format "%d\n" (1- (point))))
        (org-capture-string "Fast" "s")
        (goto-char (point-min))
        (org-narrow-to-subtree)
        (org-capture-goto-last-stored)
        (when (buffer-narrowed-p) (error "Last capture still hidden"))
        (princ (format "%d\n%s" (1- (point)) (buffer-string))))
    (delete-file file)))"""
        assert upstream(root, "", reference) == f"15\n{entry}7\n29\n{stored}"
        here = r"""(require 'org-capture)
(let* ((file (make-temp-file "capture" nil ".org" "* Work\n** Child\nbody\n* End\n"))
       (org-capture-templates '(("i" "Inbox" entry (here) "* Local" :immediate-finish t)))
       (org-adapt-indentation nil)
       (org-blank-before-new-entry '((heading . nil)))
       (org-capture-bookmark nil))
  (unwind-protect
      (progn
        (find-file file) (goto-char (point-min)) (forward-line 1) (end-of-line)
        (org-capture 0 "i")
        (org-capture-goto-last-stored)
        (princ (format "%d\n%s" (1- (point)) (buffer-string))))
    (delete-file file)))"""
        for form, output in [
            ("(end-of-line)", "16\n* Work\n** Child\n** Local\nbody\n* End\n"),
            ("(forward-char 4)", "12\n* Work\n** C\n** Local\nhild\nbody\n* End\n"),
            ("(forward-line 1) (forward-char 2)", "19\n* Work\n** Child\nbo\n** Local\ndy\n* End\n"),
            ("(forward-line 1)", "16\n* Work\n** Child\n** Local\nbody\n* End\n"),
        ]:
            assert upstream(root, "", here.replace("(end-of-line)", form)) == output
    print("GNU capture target and last stored positions, cross-file refile and outside-edit guards passed")
