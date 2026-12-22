# SPDX-License-Identifier: GPL-3.0-or-later
"""Org ID locations are hints. Unsaved text and current revisions win."""
import os
import re
from pathlib import Path
from tempfile import TemporaryDirectory
from editor_pty import editor, save, undo
from org_upstream import mx, upstream

follow, todo = b"\x03\x0f", b"\x03\x14"
create, store = mx("org-id-get-create"), mx("org-store-link")
latest = mx("org-insert-last-stored-link")

with TemporaryDirectory() as tmp:
    root = Path(tmp)
    state = dict(CHEZ_EDITOR_STATE=str(root/"state"))
    path = root/"source.org"
    other = root/"linked.org"
    raw = "* TODO Child\nSCHEDULED: <2026-02-03 Tue>\nBody\n"
    with editor(other,raw,**state) as (send,check):
        send(create+save, b"Saved")
        edited = other.read_text()
        match = re.search(r":ID: ([-a-f0-9]+)\n", edited)
        assert match and len(match[1]) == 36 and match[1][14] == "4", edited
        key = match[1]
        check(create,edited)
        check(undo,raw)
        check(b"\x1b\x1f", edited)
        check(store+b"\x1b>"+latest, edited+f"[[id:{key}][Child]]")
        check(undo,edited)
    index = root/"state"/"org-ids"/"data"
    assert key in index.read_text() and "Child" not in index.read_text()
    content = f"[[id:{key}][Here]]\n"
    with editor(path,content,**state) as (send, check):
        check(follow+todo,edited.replace("TODO","DONE"),other)
    other.write_text("* Replacement\n")
    with editor(path,content,**state) as (send, check):
        send(follow,b"Org ID not found")
        check(b"",content)
    (root/"org").mkdir()
    moved = root/"org"/"moved.org"
    moved.write_text("Preamble\n"+edited)
    with editor(path,content,**state) as (send, check):
        send(mx("org-id-update-id-locations"), b"Indexed 1 Org IDs")
        check(follow+todo,("Preamble\n"+edited).replace("TODO","DONE"),moved)
        assert "moved.org" in index.read_text() and "linked.org" not in index.read_text()
    raw = content+edited
    with editor(path,raw) as (send, check):
        send(follow,b"Org ID 1/2")
        check(b"source.org\r"+todo,raw.replace("TODO","DONE"))
    raw = "[[id:new]]\n* Live\n:PROPERTIES:\n:ID: old\n:END:\n"
    with editor(path,raw) as (send,check):
        check(b"\x0e\x03\x18pid\rnew\r\x1b<"+follow+todo,
              raw.replace("old","new").replace("* Live", "* TODO Live"))
    print("UUID creation, safe location cache, moved files, duplicate choices and live IDs passed")

    raw = "[[*Project\n  One][over\nlines]]\n* Project One\n[[*Project One]]\n"
    with editor(path,raw) as (send, check):
        check(b"\x0e\x0e"+follow+todo,raw.replace("* Project One","* TODO Project One"))
        check(undo,raw)
        check(mx("org-next-link")+mx("org-previous-link")+b"X","X"+raw)
    raw = "* Top\n:PROPERTIES:\n:ID: abc\n:END:\n"
    with editor(path,raw) as (send,check):
        check(mx("org-id-copy")+b"\x1b>\x19",raw+"abc")
        check(undo,raw)
        check(store+b"\x1b>\x03\x0c\r\r", raw+"[[id:abc][Top]]")
    extra = "(import (cf extensions))(set-default! 'org-id-link-to-org-use-id #t)"
    with editor(path,"* One\n",extra) as (send,check):
        send(store + b"\x1b>" + latest + save,b"Saved")
        doc = path.read_text()
        assert re.search(r":ID: ([a-f0-9-]+)\n:END:\n\[\[id:\1\]\[One\]\]",doc),doc
    file = root/"info[1].org"
    file.write_text("* First\n")
    with editor(path, r"[[file:info\[1\].org][Local]]") as (send,check):
        check(follow+todo,"* TODO First\n",file)
    print("Multiline targets, navigation, stored links and escaped paths passed")

    raw = ("A[fn:8] B[fn:4] Z[fn:x:alpha\nline with [[*A][link]]]\n* Notes\n"
           "[fn:4] First line\nsecond line\n\nparagraph\n\n[fn:8] Eighth\nextra\n\n\nParagraph after break.\n* End\n")
    expected = raw.split("[fn:4] First")[0] + ("\n\nParagraph after break.\n* End\n\n* Footnotes\n\n"
               "[fn:8] Eighth\nextra\n\n[fn:4] First line\nsecond line\n\nparagraph\n")
    def labels(s):
        return s.replace("[fn:8]","[fn:1]").replace("[fn:4]","[fn:2]")
    normalized = labels(expected).replace("[fn:x:alpha\nline with [[*A][link]]]","[fn:3]") + \
        "\n[fn:3] alpha\nline with [[*A][link]]\n"
    removed = raw.replace("A[fn:8]", "A").replace("\n[fn:8] Eighth\nextra\n", "")
    for name, after in [("org-footnote-sort",expected), ("org-footnote-renumber-fn:N",labels(raw)),
                        ("org-footnote-normalize",normalized), ("org-footnote-delete",removed)]:
        if "ORG_SOURCE" in os.environ:
            gnu = upstream(root, raw, f"(require 'org-footnote)(goto-char 3) ({name}) (princ (buffer-string))")
            assert gnu == after, (name,gnu,after)
        for eol in ["\n","\r\n"]:
            before = raw.replace("\n",eol)
            with editor(path,before) as (send,check):
                check(b"\x06\x06"+mx(name),after.replace("\n",eol))
                check(undo,before)
    raw = "#+STARTUP: fnlocal\n* 科学\nText[fn:2] and [fn:1].\n\n[fn:1] One\n[fn:2] Two\n** B\n"
    with editor(path,raw) as (send,check):
        check(mx("org-footnote-sort"),raw.replace("[fn:1] One\n[fn:2] Two","[fn:2] Two\n\n[fn:1] One"))
    with editor(path,"* 文\nText\n", """(import (cf extensions))
        (set-default! 'org-footnote-section "注释")""") as (send,check):
        check(b"\x0e\x05"+mx("org-footnote-new"),"* 文\nText[fn:1]\n\n* 注释\n\n[fn:1] \n")
    print("GNU multi-paragraph definitions, inline normalization, deletion, CRLF and local sorting passed")

    for raw,expected in [
        ("[[some]]\n* some\nBody <<some>>\n", "[[some]]\n* some\nBody !<<some>>\n"),
        ("[[tbl]]\n#+NAME: tbl\n| a |\n", "[[tbl]]\n!#+NAME: tbl\n| a |\n"),
        ("[[file:source.org::/ABC\\[0-9\\]+/]]\nHi ABC42\n", "[[file:source.org::/ABC\\[0-9\\]+/]]\nHi !ABC42\n"),
    ]:
        with editor(path,raw) as (send,check):
            check(follow+b"!", expected)
