# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise source actions through agenda pages, not standalone commands."""
from datetime import date, timedelta
import os
from pathlib import Path
from tempfile import TemporaryDirectory
from editor_pty import editor, save, undo, scheme
from org_upstream import mx, upstream

agenda = b"\x03a"
today = date.today()


def day(offset, suffix=""):
    return f"<{today + timedelta(days=offset):%Y-%m-%d %a}{suffix}>"


def command(name):
    return mx("org-agenda-" + name)


with TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    path = root / "events.org"
    raw = (f"* TODO Prepare :work:\nSCHEDULED: {day(1, ' 08:00')} DEADLINE: {day(2, ' 11:30')}\n"
           f"Meet {day(3, ' 16:30')} and {day(4, ' 19:30')}\n")
    with editor(path, raw) as (send, check):
        send(agenda + b"a", b"Week")
        send(b"nn" + command("date-later-hours"), b"Time stamp changed")
        send(b"s", b"Saved 1 buffer")
        changed = raw.replace("11:30", "12:30")
        assert path.read_text() == changed, path.read_text()
        send(command("undo"), b"Undid agenda edit")
        send(b"s", b"Saved 1 buffer")
        assert path.read_text() == raw, path.read_text()
        send(b"q", b"Cancelled")
    with editor(path, raw) as (send, check):
        send(agenda + b"aNNNN" + command("date-earlier-minutes"), b"Time stamp changed")
        check(b"q", raw.replace("19:30", "19:25"))
    with editor(path, raw) as (send, check):
        send(agenda + b"a!", b"Week   3 matches")
        send(b"!", b"Week   5 matches")
        send(b"vW", b"Fortnight")
        send(b"q", b"Cancelled")
    with editor(path, raw) as (send, check):
        send(agenda + b"aNNN\x1b[1;2C", b"Time stamp changed")
        check(b"q", raw.replace(day(3, " 16:30"), day(4, " 16:30")))
    print("Occurrence edit, undo, deadline toggle and fortnight view passed")

    if "ORG_SOURCE" in os.environ:
        for token, op, expected in [
            ("11:30", "(org-agenda-date-later-hours 1)", changed),
            ("19:30", "(org-agenda-date-earlier-minutes 1)", raw.replace("19:30", "19:25")),
        ]:
            actual = upstream(root, raw, f"""
              (require 'org-agenda)
              (let* ((file (expand-file-name "reference.org"))
                     (text (buffer-string))
                     (org-agenda-files (list file))
                     (org-agenda-start-day "{today.isoformat()}")
                     (org-agenda-start-on-weekday nil) (org-agenda-span 7))
                (with-temp-file file (insert text))
                (org-agenda-list)
                (goto-char (point-min))
                (search-forward "{token}")
                {op}
                (with-current-buffer (find-buffer-visiting file) (princ (buffer-string))))""")
            assert actual == expected, (actual, expected)
        print("Selected hours and minutes changes match GNU Org 9.8.13")

    tasks = ("* Trip :work:\n:PROPERTIES:\n:CATEGORY: Office\n:END:\n"
             "** TODO [#A] Paris\n:PROPERTIES:\n:EFFORT: 0:30\n:END:\n"
             "First paragraph\n6\nSeventh line\n中文行\n"
             "** TODO [#B] London\n:PROPERTIES:\n:EFFORT: 2:00\n:END:\nLONDON-BODY\n"
             "* TODO [#C] Oslo :home:\nLast note\n")
    with editor(path, tasks) as (send, check):
        send(agenda + b"t", b"Open tasks   3 matches")
        send(b"<", b"2 matches   category Office")
        send(b"^", b"top Trip")
        send(b"\\work\r", b"tag work")
        send(command("filter-by-effort") + b"<=1:30\r", b"1 matches")
        send(command("remove-filter"), b"2 matches")
        send(b"=P[a-z]+\r", b"1 matches")
        send(b"|", b"3 matches")
        send(b"]LONDON-BODY\r", b"2 matches")
        send(b"[note\r", b"1 matches")
        send(b"|{Seventh.*\r", b"1 matches")
        send(b"|~2\r", b"First 2")
        send(b"|", b"3 matches")
        send(b" ", b"First paragraph")
        send(b" ", b"Seventh line")
        send(b"\x7f", b"Entry 1/2")
        send(b"F", b"Follow mode enabled")
        send(b"n", b"LONDON-BODY")
        send(b"n", b"Last note")
        send(b"p", b"LONDON-BODY")
        send(b"F", b"Follow mode disabled")
        send(b"T", b"Tags are :work:")
        send(b"q", b"Cancelled")
    print("Composed agenda filters, inherited tags, preview, scroll and follow passed")

    with editor(path, tasks) as (send, check):
        send(agenda + b"t%Paris|Oslo\r", b"2 marked")
        send(command("bulk-toggle-all"), b"1 marked")
        send(b"BPeNd\r", b"Invalid property name")
        send(b"BPOWNER\rAlice\ryes\r", b"Updated 1 headings in 1 files")
        send(b"s", b"Saved 1 buffer")
        assert path.read_text() == tasks.replace(":EFFORT: 2:00\n", ":EFFORT: 2:00\n:OWNER: Alice\n")
        send(undo, b"Undid agenda edit")
        send(b"U", b"0 marked")
        send(b"m", b"1 marked")
        send(b"T", b"Tags are :work:")
        send(b"m", b"2 marked")
        send(b"Be1:30\ryes\r", b"Updated 2 headings")
        send(b"s", b"Saved 1 buffer")
        assert path.read_text() == tasks.replace("0:30", "1:30").replace("2:00", "1:30")
        send(b"\x1f", b"Undid agenda edit")
        # Subsequent source edits never become agenda undo candidates.
        send(b"+", b"Priority updated")
        send(b"q\x1b>new note\n" + agenda + b"t", b"Open tasks")
        send(undo, b"No current agenda edit to undo")
        send(b"q" + save, b"Saved")
        assert path.read_text().endswith("new note\n")
    with editor(path, raw) as (send, check):
        send(agenda + b"a*", b"1 marked")
        send(b"BPOWNER\rBob\ryes\r", b"Updated 1 headings in 1 files")
        send(b"s", b"Saved 1 buffer")
        assert path.read_text().count(":OWNER: Bob") == 1
        send(b"\x1f", b"Undid agenda edit")
        check(b"q", raw)
    print("Bulk actions, property validation, distinct heading identity and guarded undo passed")

    custom = """(import (cf extensions))
      (set-default! 'org-agenda-custom-commands
        '(("h" "Focus"
           ((tags-todo "+work" ((org-agenda-overriding-header "Short tasks")
                                (org-agenda-sorting-strategy (effort-up))
                                (org-agenda-max-effort 60)))
            (alltodo "" ((org-agenda-overriding-header "Later")
                         (org-agenda-sorting-strategy (priority-up))
                         (org-agenda-max-entries 2)))))
          ("p" "Alphabetical" todo "TODO" ((org-agenda-sorting-strategy (alpha-up))))
          ("z" "Bad" todo "" ((org-agenda-sorting-strategy (bogus)))))
      )"""
    with editor(path, tasks, custom) as (send, check):
        send(mx("org-agenda") + b"h", b"Short tasks")
        send(b"", b"1 matches")
        send(b"", b"Paris")
        send(b"", b"Later   2 matches")
        send(b"", b"Oslo")
        send(b"", b"London")
        send(b"nT", b"Tags are :home:")
        send(b"t", b"DONE   C-x C-s")
        send(b"s", b"Saved 1 buffer")
        assert path.read_text() == tasks.replace("TODO [#C] Oslo", "DONE [#C] Oslo")
        send(undo, b"Undid agenda edit")
        send(b"vt", b"Open tasks   3 matches")
        send(b"q" + mx("org-agenda") + b"z", b"Unknown agenda sort key")
        send(agenda + b"\x03Alph\r", b"London")
        send(b"", b"Oslo")
        send(b"", b"Paris")
        check(b"q", tasks)
    # Defaults set before package construction also install direct prefix bindings.
    profile = root / "views-init.scm"
    profile.write_text((scheme / "init.scm").read_text().replace("(profile-serve", custom + "\n(profile-serve"))
    with editor(path, tasks, CHEZ_EDITOR_PROFILE=str(profile)) as (send, check):
        send(agenda + b"h", b"Short tasks")
        send(b"q", b"Cancelled")
    print("Custom single and multi-block views, scoped sort, limits and target identity passed")

    if "ORG_SOURCE" in os.environ:
        reference = upstream(root, tasks, """
          (require 'org-agenda)
          (let* ((file (expand-file-name "custom.org"))
                 (text (buffer-string)) (org-agenda-files (list file))
                 (org-agenda-custom-commands
                    '(("h" "Focus"
                       ((tags-todo "+work" ((org-agenda-sorting-strategy '(effort-up))
                                            (org-agenda-max-effort 60)))
                        (alltodo "" ((org-agenda-sorting-strategy '(priority-up))
                                     (org-agenda-max-entries 2))))))))
            (with-temp-file file (insert text))
            (org-agenda nil "h")
            (goto-char (point-min))
            (while (re-search-forward "Paris\\\\|London\\\\|Oslo" nil t)
              (princ (match-string 0)) (terpri)))""")
        assert reference.splitlines() == ["Paris", "Oslo", "London"], reference
        print("Composite view and cumulative limits match GNU Org 9.8.13")
    exports = """(import (cf extensions))
      (set-default! 'org-agenda-custom-commands
        '(("w" "Work" tags "+work" () ("~/work.org" "~/work.html"))
          ("x" "Personal" ((tags-todo "+home")) () ("~/personal.txt"))))"""
    source = tasks.replace("Trip", "Trip <script> &")
    with editor(path, source, exports) as (send, check):
        send(mx("org-store-agenda-views"), b"Stored 3 agenda files")
        assert (root / "work.org").read_text() == source[:source.index("* TODO [#C]")]
        html = (root / "work.html").read_text()
        assert "<script>" not in html and "&lt;script&gt; &amp;" in html and "Paris" in html
        assert "Oslo" in (root / "personal.txt").read_text()
        send(agenda + b"t=Paris\r", b"1 matches")
        send(b"\x18\x17~/trip.org\r", b"Wrote agenda")
        assert (root / "trip.org").read_text() == source[source.index("** TODO"):source.index("** TODO [#B]")][1:]
        send(b"|" + command("append-agenda") + b"mwork\r", b"Tags  work")
        send(command("write") + b"~/combined.txt\r", b"Wrote agenda")
        report = (root / "combined.txt").read_text()
        assert report.count("Paris") == 2 and report.count("Oslo") == 1
        send(command("write") + b"~/events.org\r", b"Cannot overwrite an agenda source")
        send(command("write") + b"~/combined.txt\r", b"Replace")
        (root / "combined.txt").write_text("Changed on disk\n")
        send(b"yes\r", b"changed")
        assert (root / "combined.txt").read_text() == "Changed on disk\n"
        send(b"q", b"Cancelled")
    print("Custom exports, HTML escaping, nested trees, append and output guards passed")
