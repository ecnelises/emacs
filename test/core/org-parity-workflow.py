# SPDX-License-Identifier: GPL-3.0-or-later
"""Differential Org 9.8.13 checks. Each Rev case uses a real terminal session."""
import os
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, save, undo, cancel
from org_upstream import mx, upstream


inspect = r"""(import (cf extensions) (only (cf decorations) buffer-folds))
(define-interactive (inspect-lines ctx) "Visible line starts"
  (let* ((folds (buffer-folds ctx)) (n (vector-ref (ctx 'view 'line-at 0) 1))
         (lines (filter (lambda (i)
                  (let ((p (vector-ref (ctx 'view 'line-range (- i 1)) 0)))
                    (not (exists (lambda (r) (< (car r) p (+ 1 (cdr r)))) folds))))
               (cddr (iota n)))))
    (format "Visible ~a" lines)))"""
body = ("* A\n:PROPERTIES:\n:KEEP: t\n:END:\nbody\n#+begin_src python\n1\n#+end_src\n"
        "** B\nchild\n*** C\ntext\n** D :ARCHIVE:\na\n* next\n")
folded = [2, 16]
children = [2, 3, 6, 7, 8, 9, 10, 14, 16]
expanded = [2, 3, 6, 7, 8, 9, 10, 11, 12, 13, 14, 16]
cases = [
    ("showeverything", [list(range(2, 17)), folded, sorted(children+[4, 5]), sorted(expanded+[4, 5])]),
    ("showall", [expanded, folded, children, expanded]),
    ("overview hideblocks", [[2, 16], [2, 3, 6, 7, 10, 14, 16], [2, 3, 6, 7, 10, 11, 12, 13, 14, 16], folded]),
    ("content", [[2, 10, 12, 14, 16], folded, children, expanded]),
    ("showall nohidedrawers", [sorted(expanded+[4, 5]), folded, sorted(children+[4, 5]), sorted(expanded+[4, 5])]),
]
with TemporaryDirectory() as tmp:
    root = Path(tmp)
    path = root/"reference.org"
    for mode, states in cases:
        raw = "#+STARTUP: " + mode + "\n" + body
        if "ORG_SOURCE" in os.environ:
            output = upstream(root, raw, """
              (forward-line)
              (dotimes (i 4)
                (save-excursion
                  (while (not (eobp))
                    (unless (invisible-p (point)) (princ (format "%d " (line-number-at-pos))))
                    (forward-line)))
                (terpri)
                (let ((this-command 'org-cycle) (last-command 'org-cycle)) (org-cycle)))""")
            assert [list(map(int, s.split())) for s in output.splitlines()] == states, output
        for i, visible in enumerate(states):
            with editor(path, raw, inspect) as (send, check):
                target = ("Visible (" + " ".join(map(str,visible)) + ")").encode()
                send(b"\x0e" + b"\t"*i + mx("inspect-lines"), target)
                check(b"", raw)
    print("20 local visibility states matched the Org 9.8.13 fixtures")
    raw = "* Alpha\nbody text\n** Beta\nchild body\n* Next\nother\n"
    for offset in (1, 3, 5, 7):
        split = offset if offset > 1 else len("* Alpha")
        expected = raw[:split]+"\n"+raw[split:]
        if "ORG_SOURCE" in os.environ:
            result = upstream(root, raw, f"""
              (org-cycle) (forward-char {offset}) (call-interactively 'org-return)
              (save-excursion (goto-char 1) (forward-line)
                (while (not (eobp))
                  (unless (invisible-p (point)) (princ (format "%d " (line-number-at-pos))))
                  (forward-line)))
              (terpri) (princ (buffer-string))""")
            assert result == "2 3 6 7 \n" + expected, (offset, result)
        with editor(path,raw,inspect) as (send,check):
            send(b"\t" + b"\x06"*offset + b"\r" + mx("inspect-lines"), b"Visible (2 3 6 7)")
            check(b"",expected)
    joined = raw.replace("child body\n", "child body")
    if "ORG_SOURCE" in os.environ:
        result = upstream(root, raw, """
          (org-cycle) (forward-line 4) (org-delete-backward-char 1)
          (save-excursion (goto-char 1)
            (while (not (eobp))
              (unless (invisible-p (point)) (princ (char-to-string (char-after))))
              (forward-char)))
          (princ (buffer-string))""")
        assert result == "* Alpha* Next\nother\n" + joined, result
    for newline in ("\n", "\r\n"):
        doc = raw.replace("\n", newline)
        with editor(path, doc, inspect) as (send, check):
            output = send(b"\t\x0e\x7f"+mx("inspect-lines"), b"Visible (5)")
            assert "…* Next".encode() in output, output[-450:]
            check(b"", joined.replace("\n", newline))
            check(b"!", joined.replace("* Next", "!* Next").replace("\n", newline))
    for body_text in ("body text", "中文", "  body"):
        doc = raw.replace("body text", body_text)
        expected = doc.replace(body_text, ("** " + body_text[1:] if body_text.startswith(" ") else
                                           body_text[0] + "\n** " + body_text[1:]), 1)
        if "ORG_SOURCE" in os.environ:
            assert upstream(root, doc, "(forward-line) (org-insert-subheading nil) (princ (buffer-string))") == expected
        with editor(path, doc) as (send, check):
            check(b"\x0e" + mx("org-insert-subheading"), expected)
    print("Fold edges, visible joined text and subheadings matched the Org 9.8.13 fixtures")
    extra = """(import (cf extensions))
    (set-default! 'org-num-max-level 2)
    (set-default! 'org-num-skip-tags '("skip"))
    (set-default! 'org-num-skip-unnumbered #t)
    (set-default! 'org-num-skip-footnotes #t)
    (set-default! 'org-num-skip-commented #t)
    (set-default! 'org-timestamp-custom-formats '("[%Y年%-m月%d日]" . "<%F %I:%M%p>"))"""
    raw = ("#+STARTUP: num customtime showeverything\n* A\n** B\n*** C\n* TODO COMMENT hidden\n"
           "** I\n* Y :skip:\n* WithProperty\n:PROPERTIES:\n:UNNUMBERED: t\n:END:\n"
           "** Also\n* Footnotes\n* Z\n<2024-02-29 Thu> [2024-02-29 Thu 17:25-18:30 +1w]\n")
    with editor(path, raw, extra) as (send, check):
        frame = send(b"\x03;s", b"Syntax colors off").decode()
        for expected in ("* 1 A", "  * 1.1 B", "    * C", "* TODO COMMENT hidden",
                         "  * I", "* Y :skip:", "* WithProperty", "  * Also", "* Footnotes", "* 2 Z",
                         "<2024年2月29日> [2024-02-29 05:25PM-18:30 +1w]"):
            assert expected in frame, (expected, frame)
        check(b"",raw)
    raw = "- top\n  - child\n    deeper\n  - peer\n- tail\n"
    with editor(path, raw) as (send, check):
        send(b"\t",b"Subtree folded")
        assert b"child" in send(b"\t",b"Showing children")
        assert b"deeper" in send(b"\t",b"Subtree expanded")
        check(b"",raw)

    todo, end = b"\x03\x14", b"\x1b>"
    settings = ("#+TODO: TODO WAIT | DONE\n#+SEQ_TODO: IDEA BUILD | SHIP STOP\n"
                "#+TYP_TODO: Zeal Ellen | BOTH\n")
    cases = [
        ("WAIT", "DONE", todo, "nil"),
        ("DONE", "", todo, "nil"),
        ("SHIP", "STOP", todo, "nil"),
        ("Zeal", "BOTH", todo, "nil"),
        ("DONE", "IDEA", b"\x1b[1;2C", "'right"),
        ("IDEA", "DONE", b"\x1b[1;2D", "'left"),
        ("WAIT", "IDEA", b"\x1b[1;6C", "'nextset"),
        ("BUILD", "TODO", b"\x1b[1;6D", "'previousset"),
        ("Ellen", "TODO", b"\x15\x15" + todo, "'(16)"),
        ("", "WAIT", b"\x1b5" + todo, "5"),
    ]
    for before, after, keys, arg in cases:
        def doc(state):
            return settings + "* " + (state + " " if state else "") + "Ship the editor\n"
        raw, expected = doc(before), doc(after)
        if "ORG_SOURCE" in os.environ:
            result = upstream(root, raw, f"""
              (forward-line 3)
              (let ((this-command 'org-todo) (last-command 'forward-line))
                (org-todo {arg})) (princ (buffer-string))""")
            assert result == expected, (result, expected)
        with editor(path, raw) as (send, check):
            check(b"\x0e"*3+keys, expected)
            check(undo, raw)
    print("Typed and sequential workflows, prefix arguments and shifted arrows passed")
    raw = "#+TODO: TODO(t) | DONE(d)\n#+TODO: OTHER(t) | FINISHED(d)\n* OTHER X\n"
    with editor(path, raw) as (send, check):
        send(end+todo, b"[d]FINISHED")
        check(b"d", raw.replace("OTHER X", "FINISHED X"))
        check(todo + b" ", raw.replace("OTHER X", "X"))
        send(todo + cancel, b"Cancelled")
        check(undo, raw.replace("OTHER X", "FINISHED X"))
    with editor(path,raw,"(import (cf extensions))(set-default! 'org-use-fast-todo-selection #f)") as (send, check):
        check(end+todo, raw.replace("OTHER X", "FINISHED X"))
    extra = """(import (cf extensions))
        (set-default! 'org-enforce-todo-dependencies #t)
        (set-default! 'org-enforce-todo-checkbox-dependencies #t)"""
    raw = "* TODO Parent\n:PROPERTIES:\n:ORDERED: t\n:END:\n** TODO A\n** TODO B\n*** TODO Child\n"
    with editor(path,raw,extra) as (send, check):
        send(todo, b"Blocked by TODO A")
        send(end+todo, b"Blocked by TODO A")
        check(b"\x15"*3 + todo, raw.replace("TODO Child", "DONE Child"))
        check(undo, raw)
    raw = "* TODO Task\n- [ ] incomplete\n#+begin_src\n- [ ] false\n#+end_src\n"
    with editor(path,raw,extra) as (send, check):
        send(todo, b"Blocked by an unchecked")
        check(b"\x0e\x03\x03"+todo, raw.replace("TODO Task","DONE Task").replace("[ ] incomplete","[X] incomplete"))
    raw = "#+TODO: TODO(t) | DONE(d!)\n* Parent\n:PROPERTIES:\n:LOG_INTO_DRAWER: HISTORY\n:END:\n** TODO B\n"
    with editor(path,raw) as (send,check):
        send(end+todo+b"d"+save, b"Saved")
        assert "** DONE B\n:HISTORY:\n- State" in path.read_text()
        send(todo+b"t"+todo+b"d"+save, b"Saved")
        assert path.read_text().count(":HISTORY:") == 1 and path.read_text().count("- State") == 2
    print("Fast keys, dependencies, checkboxes, cancellation and inherited log drawer passed")

    agenda = b"\x03a"
    raw = ("#+FILETAGS: :wide:\n#+FILETAGS: :team:\n#+TAGS: [ GTD : Stage Project ]\n"
           "#+TAGS: { Stage : start(s) hold(h) }\n#+TAGS: [ Project : {proj_.+} ]\n"
           "#+PROPERTY: Team code\n#+PROPERTY: Team+ red\n* Parent :start:personal:\n"
           ":PROPERTIES:\n:Team+: next\n:END:\n** TODO Child :foo:\n"
           ":PROPERTIES:\n:Team+: final\n:END:\n*** Grand\n* TODO Ship :proj_rev:\n")
    extra = """(import (cf extensions))
       (set-default! 'org-use-property-inheritance '("TEAM"))
       (set-default! 'org-tags-exclude-from-inheritance '("personal"))"""
    with editor(path, raw, extra) as (send, check):
        for query, count in [("GTD", 4), ("+Stage+team+wide-personal", 2), ("Project", 1),
                             ('TEAM="code red next final"', 2), ('TEAM="code red"', 1)]:
            send(agenda + b"m" + query.encode() + b"\r", f"{count} matches".encode())
            send(b"q", b"Cancelled")
        check(b"\x0e"*7 + b"\x03\x11h\r", raw.replace(":start:personal:",":personal:hold:"))
    with editor(path, raw, "(import (cf extensions))(set-default! 'org-use-tag-inheritance #f)") as (send, check):
        send(agenda + b"mGTD\r", b"2 matches")
        send(b"q"+agenda+b"mwide\r", b"No matching entries")
        send(b"q", b"Cancelled")
    print("Nested, regular expression and exclusive tag groups, additive properties and inheritance passed")

    raw = "#+STARTUP: logdrawer\n* TODO Parent\nBody\n"
    extra = "(import (cf extensions))(set-default! 'org-log-note-buffer #t)"
    finish, abort = b"\x03\x03", b"\x03\x0b"
    with editor(path, raw, extra) as (send, check):
        send(b"\x0e\x03\x1a", b"Org note. C-c C-c")
        send(b"Ignore\rthis" + abort, b"Note cancelled")
        check(b"", raw)
        send(b"\x15"+todo, b"Org note. C-c C-c")
        assert path.read_text() == raw
        send("第一段\r第二段\r:END:".encode()+finish, b"DONE")
        send(save, b"Saved")
        updated = path.read_text()
        assert '* DONE Parent\n:LOGBOOK:\n- State "DONE"' in updated, updated
        assert "  第一段\n  第二段\n  ,:END:\n:END:\nBody" in updated, updated
        check(undo, raw)
    with editor(path, raw) as (send,check):
        send(b"\x0e\x15\x03\x1a", b"Org note. C-c C-c")
        send(b"One\rTwo"+finish, b"Note added")
        send(save, b"Saved")
        assert "\n  One\n  Two\n:END:\n" in path.read_text()
        check(undo, raw)
    print("Multiline logs, escaped drawer delimiters, cancellation and atomic undo passed")

    samples = [
        ("* Project [/]\n** TODO Test\n** DONE Other\n", 1, True, "* Project [2/2]\n** DONE Test\n** DONE Other\n"),
        ("* Project [0%]\n** TODO Test\n** Other\n*** TODO Deep\n", 1, True,
         "* Project [100%]\n** DONE Test\n** Other\n*** TODO Deep\n"),
        ("* Project [0%]\n** Group\n*** TODO X\n", 2, True, "* Project [0%]\n** Group\n*** DONE X\n"),
        ("* Project [/]\n- [ ] Group [0/2]\n  - [ ] First\n  - [ ] Second\n- [ ] Tail\n", 2, False,
         "* Project [0/2]\n- [-] Group [1/2]\n  - [X] First\n  - [ ] Second\n- [ ] Tail\n"),
    ]
    for raw, n, task, expected in samples:
        if "ORG_SOURCE" in os.environ:
            el = '(org-todo "DONE")' if task else '(org-toggle-checkbox)'
            result = upstream(root, raw, f"(forward-line {n}) {el} (princ (buffer-string))")
            assert result == expected, result
        with editor(path, raw) as (send,check):
            check(b"\x0e"*n+(todo if task else b"\x03\x03"), expected)
            check(undo, raw)
    raw = "* Project [0/2]\n** TODO One\n** TODO Two\n"
    with editor(path,raw) as (send,check):
        send(agenda+b"t*BtDONE\ryes\r", b"Updated 2 headings")
        check(b"q", raw.replace("0/2","2/2").replace("** TODO","** DONE"))
        check(undo,raw)
    raw = "* Project [0%]\n:PROPERTIES:\n:COOKIE_DATA: todo recursive\n:END:\n** Group\n*** TODO One\n"
    with editor(path,raw) as (send,check):
        check(end+todo,raw.replace("0%","100%").replace("*** TODO","*** DONE"))
    print("Hierarchical task and checkbox cookies and bulk updates passed")

    raw = "#+TAGS: [ Project : sprint ]\n* Plan :sprint:\n"
    with editor(path, raw) as (send, check):
        send(mx("org-toggle-tags-groups"),b"Tag groups disabled")
        send(agenda+b"mProject\r",b"No matching entries")
        send(b"q"+mx("org-toggle-tags-groups"),b"Tag groups enabled")
        send(agenda+b"mProject\r",b"1 matches")
        send(b"q",b"Cancelled")
    with editor(path, "* Test\n") as (send, check):
        check(b"\x1b>"+mx("org-insert-entity")+b"alpha\r","* Test\n\\alpha")
        check(undo+b"\x15"+mx("org-insert-entity")+b"alpha\r","* Test\nα")
    with editor(path, "") as (send, check):
        send(mx("org-entities-create-table")+save,b"Saved",12)
        lines = path.read_text().split("\n")
        assert len(lines) == 417 and all(s.count("|")==9 for s in lines[:1]+lines[2:-1]),(len(lines),lines[:2])
        assert any("lambda" in s and "&lambda;" in s and "λ" in s for s in lines)
        assert any("vbar" in s and "\\vert{}" in s for s in lines)
        if "ORG_SOURCE" in os.environ:
            names = upstream(root, "", """(require 'org-entities)
                 (dolist (e org-entities) (when (consp e) (princ (string-trim (car e))) (terpri)))""")
            assert [s.split("|")[1].strip() for s in lines[2:-1]] == names.splitlines()
        check(undo,"")
    print("Tag group toggle and 414 GNU entity rows, escaping, insertion and undo passed")
