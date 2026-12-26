# SPDX-License-Identifier: GPL-3.0-or-later
"""Tree clipboard, clone, level changes and region wrappers in real Org buffers."""
import json
import os
from pathlib import Path
import re
from tempfile import TemporaryDirectory

from editor_pty import editor, save, undo
from org_upstream import mx, reference_edits

outline = b"\x03\x18"
clone, drawer, block = [outline + bytes([c]) for c in b"cdT"]
copy, cut, paste = [outline + bytes([c]) for c in (0x1b, 0x17, 0x19)]
copy += b"w"
prefix = b"\x15"
tree = "** hello\nchild\n*** inside\n"
base = "* A\n** Ch|ild\ntext\n*** grand\nbody\n** Sibling\n"
monthly = "* |A\n<2024-01-31 Wed 23:05> [2024-02-29 Thu]\n** Child\n* B\n"
weekly = "* |A\n<2024-01-31 Wed .+1w -2d>\n* B\n"
logs = "* A\n:LOGBOOK:\nCLOCK: [2024-03-10 Sun 09:00]--[2024-03-10 Sun 09:45] =>  0:45\n:END:\nbody\n"
cases = [
    (base, mx("org-do-promote"), "(org-do-promote)", base.replace("** Ch", "* Ch")),
    (base, mx("org-do-demote"), "(org-do-demote)", base.replace("** Ch", "*** Ch")),
    ("|* Single\n", mx("org-do-demote"), "(org-do-demote)", "|** Single\n"),
    ("* A\n** Child\n** |", mx("org-cycle-level"), "(org-cycle-level)", "* A\n** Child\n*** |"),
    ("* A\n** Child\n*** |", mx("org-cycle-level"), "(org-cycle-level)", "* A\n** Child\n* |"),
    ("* TODO [#A] Hi| :foo:\ntext\n", mx("org-toggle-comment"), "(org-toggle-comment)",
     "* TODO [#A] COMMENT Hi| :foo:\ntext\n"),
    ("* |One\n** Child\n* next\n", mx("org-insert-heading-after-current"), "(org-insert-heading-after-current)",
     "* One\n** Child\n* |\n* next\n"),
    ("|* A\ntext", clone+b"1\r", '(org-clone-subtree-with-time-shift 1 "")', "|* A\ntext\n* A\ntext\n"),
    ("|"+logs+"* B\n", clone+b"1\r\r", '(org-clone-subtree-with-time-shift 1 "")', "|"+logs+"* A\nbody\n* B\n"),
    (monthly, clone+b"2\r+1m\r", '(org-clone-subtree-with-time-shift 2 "+1m")',
     "|* A\n<2024-01-31 Wed 23:05> [2024-02-29 Thu]\n** Child\n"
     "* A\n<2024-03-02 Sat 23:05> [2024-03-29 Fri]\n** Child\n"
     "* A\n<2024-03-31 Sun 23:05> [2024-04-29 Mon]\n** Child\n* B\n"),
    (weekly, clone+b"1\r+1w\r", '(org-clone-subtree-with-time-shift 1 "+1w")',
     "|* A\n<2024-01-31 Wed -2d>\n* A\n<2024-02-07 Wed -2d>\n* A\n<2024-02-14 Wed .+1w -2d>\n* B\n"),
    ("* |A\n<2024-01-31 Wed 23:05-23:55 +1d -2d>\n* B\n", clone+b"1\r+2h\r",
     '(org-clone-subtree-with-time-shift 1 "+2h")',
     "|* A\n<2024-01-31 Wed 23:05-23:55 -2d>\n* A\n<2024-02-01 Thu 01:05-01:55 -2d>\n"
     "* A\n<2024-02-01 Thu 03:05-03:55 +1d -2d>\n* B\n"),
    ("* |A\n<2024-02-29> [2024-02-29]\n", clone+b"1\r+1y\r", '(org-clone-subtree-with-time-shift 1 "+1y")',
     "|* A\n<2024-02-29> [2024-02-29]\n* A\n<2025-03-01 Sat> [2025-03-01 Sat]\n"),
    ("* A\ntex|t\n* B\n", drawer+b"Test\r", '(org-insert-drawer nil "Test")', "* A\ntex\n:Test:\n|\n:END:\nt\n* B\n"),
    ("* A\ntex|t\n* B\n", prefix+drawer, "(org-insert-drawer t)", "* A\n:PROPERTIES:\n|\n:END:\ntext\n* B\n"),
    ("* A\n|body\n* Next\n", block+b"s", '(org-insert-structure-template "src")', "* A\n#+begin_src |\n#+end_src\nbody\n* Next\n"),
    ("* A\n  |body\n* Next\n", block+b"e", '(org-insert-structure-template "example")',
     "* A\n  #+begin_example\n  |#+end_example\n  body\n* Next\n"),
    ("* A\nabc|def\n", block+b"q", '(org-insert-structure-template "quote")',
     "* A\nabc\n#+begin_quote\n|#+end_quote\ndef\n"),
    ("|", block+b"\tsrc python\r", '(org-insert-structure-template "src python")', "#+begin_src python\n|#+end_src\n"),
    ("* A\n|abc\n", b"\x03:", "(org-toggle-fixed-width)", "* A\n: |abc\n"),
    ("* A\n: t|est\nabc\n", b"\x03:", "(org-toggle-fixed-width)", "* A\n|test\nabc\n"),
    ("ab|cd", outline+b"\x06*", "(org-emphasize ?*)", "ab *|* cd"),
]
for source, key, level, expected in [
    ("|* Top\n", b"", "nil", "|* hello\nchild\n** inside\n* Top\n"),
    ("* A\n*** |\n* B\n", b"", "nil", "* A\n|*** hello\nchild\n**** inside\n* B\n"),
    (base, b"", "nil", "* A\n** Child\ntext\n|*** hello\nchild\n**** inside\n*** grand\nbody\n** Sibling\n"),
    (base, prefix, "'(4)", "* A\n** Child\ntext\n*** grand\nbody\n|** hello\nchild\n*** inside\n** Sibling\n"),
    (base, prefix*2, "'(16)", "* A\n** Child\ntext\n|*** hello\nchild\n**** inside\n*** grand\nbody\n** Sibling\n"),
    (base, b"\x1b4", "4", "* A\n** Child\ntext\n|**** hello\nchild\n***** inside\n*** grand\nbody\n** Sibling\n"),
]:
    cases.append((source, key+paste, f"(org-paste-subtree {level} {json.dumps(tree)})", expected))

with TemporaryDirectory() as tmp:
    root = Path(tmp)
    path = root / "tree.org"
    if "ORG_SOURCE" in os.environ:
        results = reference_edits(root, [(raw, form) for raw, _, form, _ in cases])
        for result, (raw, _, form, expected) in zip(results, cases):
            assert result == expected, (form, raw, result, expected)
    for raw, keys, form, expected in cases:
        extra = f"""(import (cf extensions))
        (define-interactive (place-point ctx) "Go to scalar offset"
          (ctx 'copy-text {json.dumps(tree)}) (ctx 'move {raw.index('|')} #f) "Ready")
        (define-interactive (where-point ctx) "Current position"
          (let-values (((p m) (ctx 'selection))) (format "Position ~a!" p)))"""
        with editor(path, raw.replace("|", ""), extra) as (send, check):
            send(mx("place-point"), b"Ready")
            send(keys+mx("where-point"), f"Position {expected.index('|')}!".encode())
            check(b"", expected.replace("|", ""))
            check(undo, raw.replace("|", ""))
    print(f"{len(cases)} complete subtree, clone and template edits matched Org 9.8.13 fixtures")
    adjusted = r"""(import (cf extensions))
    (set-default! 'org-yank-adjusted-subtrees #t)
    (define-interactive (prepare-tree ctx) "Populate the kill ring"
      (ctx 'copy-text "plain") (ctx 'copy-text "** Hello\nchild") "Ready")"""
    with editor(path, "* Root\n", adjusted) as (send, check):
        check(mx("prepare-tree") + b"\x19\x1byplain\r", "plain* Root\n")
        check(undo, "* Hello\nchild\n* Root\n")
        check(undo, "* Root\n")
    for eol in ("\n", "\r\n"):
        raw = ("* A\n** 你好\ntext\n* B\n").replace("\n", eol)
        with editor(path, raw) as (send, check):
            send(b"\x0e"+copy, b"Subtree copied")
            check(b"\x1b>"+paste, raw+"* 你好"+eol+"text"+eol)
            check(undo, raw)
        with editor(path, raw) as (send, check):
            send(b"\x0e"+cut, b"Subtree cut")
            check(b"\x1b>"+prefix*2+paste, ("* A\n* B\n** 你好\ntext\n").replace("\n", eol))
        with editor(path, raw) as (send, check):
            check(b"\x18h"+block+b"e", ("#+begin_example\n,* A\n,** 你好\ntext\n,* B\n#+end_example\n").replace("\n", eol))
            check(undo, raw)
        with editor(path, raw) as (send, check):
            send(mx("org-convert-to-oddeven-levels"), b"Not all levels are odd")
            check(mx("org-convert-to-odd-levels")+b"yes\r", raw.replace("** ", "*** "))
            check(mx("org-convert-to-oddeven-levels")+b"yes\r", raw)
        body = ("abc\n123\n").replace("\n", eol)
        with editor(path, body) as (send, check):
            check(b"\x18h"+drawer+b"TEST\r", ":TEST:"+eol+body+":END:"+eol)
            check(undo, body)
    with editor(path, "* A\n<2023-01-01 Sun>\n") as (send, check):
        send(clone+b"1\r+2Q\r", b"Use a shift like")
        send(clone+b"1001\r", b"Choose 0 to 1000 clones")
        check(prefix+clone+b"1\r", "* A\n<2023-01-01 Sun>\n"*2)
    ids = "* A\n:PROPERTIES:\n:ID: root\n:END:\n** B\n:PROPERTIES:\n:ID: nested\n:END:\n"
    with editor(path, ids) as (send, check):
        send(clone+b"2\r"+save, b"Saved")
        values = re.findall(r"^:ID: (.*)$", path.read_text(), re.M)
        assert len(values) == len(set(values)) == 6 and values[:2] == ["root", "nested"], values
        check(undo, ids)
    opts = "(import (cf extensions)) (set-default! 'org-clone-delete-id #t)"
    with editor(path, ids, opts) as (send, check):
        check(clone+b"1\r", ids+"* A\n** B\n")
    with editor(path, "* Hi\n#+begin_src text\n** keep\n#+end_src\n*** Real\n") as (send, check):
        check(mx("org-convert-to-oddeven-levels")+b"yes\r", "* Hi\n#+begin_src text\n** keep\n#+end_src\n** Real\n")
    with editor(path, "*foo*") as (send, check):
        check(b"\x18h"+outline+b"\x06/", "/foo/")
        check(b"\x18h"+outline+b"\x06 ", "foo")
    with editor(path, "* Parent\n** Task\n** ") as (send, check):
        check(b"\x1b>\t", "* Parent\n** Task\n*** ")
        check(b"\t", "* Parent\n** Task\n* ")
        check(b"\t", "* Parent\n** Task\n** ")
    with editor(path, "* One\ntext\n* Two\ntext\n* Three\n") as (send, check):
        send(b"\x1b2"+copy, b"Subtree copied")
        check(b"\x1b>"+paste, "* One\ntext\n* Two\ntext\n* Three\n* One\ntext\n* Two\ntext\n")
    with editor(path, "* A\n** B\n:PROPERTIES:\n:VAL: v\n:END:\n*** C\n") as (send, check):
        check(b"\x0e\x1b;", "* A\n** COMMENT B\n:PROPERTIES:\n:VAL: v\n:END:\n*** C\n")
    with editor(path, "body\n", "(import (cf extensions)) (set-default! 'org-structure-template-alist '((\"p\" . \"src python\")))") as (send, check):
        check(block+b"p", "#+begin_src python\n#+end_src\nbody\n")
    print("Clipboard, region wrapping, conversions, clone IDs, CRLF, invalid shifts and undo passed")
