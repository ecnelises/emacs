# SPDX-License-Identifier: GPL-3.0-or-later
"""Trusted, fixed examples only, run in a fresh directory and profile."""
from pathlib import Path
import os
from tempfile import TemporaryDirectory

from editor_pty import editor, undo, cancel
from org_upstream import mx, upstream

keys, execute, edit = b"\x03\x16", b"\x03\x16eyes\r", b"\x03'"
examples = [
    ("#+name: calc\n", "python :var x=41 :results value", "return x+1", " calc", ": 42"),
    ("", "python :results output", "print('a\\nb')", "", ": a\n: b"),
    ("", "python :results table", "return [[1,2],[2,3]]", "", "| 1 | 2 |\n| 2 | 3 |"),
    ("", "python :results value list", "return [1,2,3]", "", "- 1\n- 2\n- 3"),
    ("", "sh :results output drawer", "echo hello", "", ":results:\nhello\n:end:"),
    ("", "sh :results output code", "echo hello", "", "#+begin_src sh\nhello\n#+end_src"),
    ("", "sh :results output verbatim", "echo 1\necho 2", "", ": 1\n: 2"),
    ("", "ruby", "1+2", "", ": 3"),
    ("", "python :results output :wrap example", "print('Test')", "", "#+begin_example\nTest\n#+end_example"),
    ("#+name: tab\n|x|y|\n|---+---|\n|1|2|\n|3|4|\n\n", "python :var data=tab :results value",
     "return sum(r[1] for r in data)", "", ": 6"),
    ("#+name: helper\n#+begin_src python\nx=42\n#+end_src\n\n", "python :noweb yes :results value",
     "<<helper>>\nreturn x+1", "", ": 43"),
    ("#+PROPERTY: header-args:python :var x=3\n* Other\n:PROPERTIES:\n:header-args: :var y=4\n:END:\n"
     "#+header: :var z=5\n", "python :var x=2", "return x*y*z", "", ": 40"),
]
with TemporaryDirectory(prefix="Babel blocks ") as t:
    root = Path(t)
    path = root / "代码.org"
    for i, (prefix, language, body, name, result) in enumerate(examples):
        doc = f"{prefix}#+begin_src {language}\n{body}\n#+end_src\n"
        expected = doc + f"\n#+RESULTS:{name}\n{result}\n"
        if "ORG_SOURCE" in os.environ:
            actual = upstream(t, doc, r"""(require 'ob-python) (require 'ob-ruby) (require 'ob-shell)
               (goto-char (point-max)) (search-backward "#+begin_src")
               (let ((org-babel-python-command "python3") (org-confirm-babel-evaluate nil))
                 (org-babel-execute-src-block)) (princ (buffer-string))""")
            assert actual == expected, (i, actual, expected)
        with editor(path, doc) as (send, check):
            at = b"\x1b>\x10\x10"
            send(at + execute, b"Updated Org results")
            check(b"", expected)
            send(execute, b"Updated Org results")
            check(b"", expected)
            send(keys + b"k", b"Removed Org results")
            check(b"", doc + "\n")
            check(undo, expected)
    print("Org block execution, variables, inherited headers and result shapes passed", len(examples), flush=True)

    for lang, first, second in [
        ("python", "answer = 21", "print(answer*2)"),
        ("ruby", "answer = 21", "puts answer*2"),
        ("sh", "answer=21", 'echo "$((answer*2))"'),
        ("scheme", "(define answer 21)", "(display (* answer 2))"),
    ]:
        a = f"#+begin_src {lang} :session foo :results output\n{first}\n#+end_src\n"
        b = f"#+begin_src {lang} :session foo :results output\n{second}\n#+end_src\n"
        with editor(path, a + b) as (send, check):
            send(keys + b"lyes\r", b"Session foo loaded")
            send(keys + b"n\x03\x03yes\r", b"Updated Org results")
            check(b"", a + b + "\n#+RESULTS:\n: 42\n")
            send(mx("org-babel-stop-session"), b"Closed block session")
            check(undo, a + b)
    print("Persistent Python, Ruby, shell and Chez sessions passed", flush=True)

    a = "#+begin_src sh :results output\necho first\n#+end_src\n"
    b = "#+begin_src python :results output\nprint(2)\n#+end_src\n"
    skip = "#+begin_src sh :eval never\ntouch denied\n#+end_src\n"
    doc = "* Do\n" + a + b + "* Skip\n" + skip
    result = "* Do\n" + a + "\n#+RESULTS:\n: first\n\n" + b + "\n#+RESULTS:\n: 2\n\n* Skip\n" + skip
    for op in (b"b", b"s"):
        with editor(path, doc) as (send, check):
            send(keys + op + b"yes\ryes\r", b"Updated 2 Org results")
            check(b"", result)
            check(undo, doc)
            send(keys + op + b"yes\rno\r", b"Cancelled")
            check(b"", doc)
    doc = a + b.replace("print(2)", "raise ValueError()")
    with editor(path, doc) as (send, check):
        send(keys + b"byes\ryes\r", b"Block failed")
        check(b"", doc)
    assert not (root / "denied").exists()
    print("Batch, subtree, disabled evaluation, cancellation and atomic result publication passed", flush=True)

    named = "#+name: demo\n" + a + "* More\n\n#+RESULTS: demo\n: old\n\ntail\n"
    with editor(path, named) as (send, check):
        send(b"\x0e" + execute, b"Updated Org results")
        check(b"", named.replace(": old", ": first"))
        check(undo, named)
    for how, replaced in [("append", "old\n: first"), ("prepend", "first\n: old")]:
        doc = named.replace("output", "output " + how)
        with editor(path, doc) as (send, check):
            send(b"\x0e" + execute, b"Updated Org results")
            check(b"", doc.replace("old", replaced))
    doc = a.replace("output", "output :cache yes")
    with editor(path, doc) as (send, check):
        send(execute, b"Updated Org results")
        send(keys + b"e", b"Using cached Org results")
        check(undo, doc)
    bad = a + "\n#+RESULTS:\nkeep me\n"
    with editor(path, bad) as (send, check):
        send(keys + b"e", b"Unrecognized existing result format")
        check(b"", bad)
    print("Named output elsewhere, append, prepend, caching and unknown boundaries passed", flush=True)

    doc = "  #+begin_src python\r\n  val = 4\r\n  #+end_src\r\n"
    with editor(path, doc) as (send, check):
        send(edit, b"Edit source.")
        send(b"\x05\x7f8\x18\x13", b"Applied to Org buffer")
        send(b"\x7f9" + edit, b"Org source edit finished")
        check(b"", doc.replace("  val = 4", "    val = 9"))
        check(undo, doc.replace("  val = 4", "    val = 8"))
        check(undo, doc)
        send(edit + b"no\x03\x0b", b"Org source edit cancelled")
        check(b"", doc)
    print("Language-mode source editing, intermediate save, exit, abort and CRLF passed", flush=True)

    doc = ("#+name: library\n#+begin_src python\nk = 7\n#+end_src\n\n"
           "#+begin_src python :noweb yes :tangle lib.py\n<<library>>\nprint(k)\n#+end_src\n"
           "#+begin_src python :tangle lib.py\nprint(k+1)\n#+end_src\n"
           "#+begin_src sh :tangle sub.sh\necho ok\n#+end_src\n")
    py, sh = root / "lib.py", root / "sub.sh"
    with editor(path, doc) as (send, check):
        send(keys + b"tyes\rno\r", b"Cancelled. No files written")
        assert not py.exists() and not sh.exists()
        send(keys + b"tyes\ryes\r", b"Tangled 3 blocks to 2 files")
        assert py.read_text() == "k = 7\nprint(k)\n\nprint(k+1)\n"
        assert sh.read_text() == "echo ok\n"
        check(b"", doc)
    with editor(path, doc.replace("lib.py", "../outside.py")) as (send, check):
        send(keys + b"t", b"Unsafe or external tangle destination")
    with editor(path, "#+name: cycle\n#+begin_src sh :noweb yes\n<<cycle>>\n#+end_src\n") as (send, check):
        send(b"\x0e" + keys + b"v", b"Circular noweb reference")
    print("Grouped tangle, expansion, preflight cancellation and boundary checks passed")

    doc = '#+begin_src sh :var text="a \'<hello> $(echo BAD)" :results output\nprintf "%s\\n" "$text"\n#+end_src\n'
    with editor(path, doc) as (send, check):
        send(execute, b"Updated Org results")
        out = doc + "\n#+RESULTS:\n: a '<hello> $(echo BAD)\n"
        check(b"", out)
        send(mx("org-babel-hide-result-toggle"), b"Results folded")
        send(mx("org-babel-hide-result-toggle"), b"Results visible")
        send(b"\x1b>\x10\x10\t", b"Results folded")
        send(b"\t", b"Results visible")
        check(b"", out)
    doc = '#+begin_src python :var n=1.25\nreturn n * 2\n#+end_src\n'
    with editor(path, doc) as (send, check):
        send(execute, b"Updated Org results")
        check(b"", doc + "\n#+RESULTS:\n: 2.5\n")
    doc = "#+PROPERTY: header-args:sh :eval never\n* No\n#+begin_src sh :results silent\ntouch denied\n#+end_src\n"
    with editor(path, doc) as (send, check):
        send(b"\x0e\x0e" + keys + b"e", b"Execution disabled by :eval")
        check(b"", doc)
    doc = "#+begin_src sh :session long :results output\nsleep 5; touch denied\n#+end_src\n"
    with editor(path, doc) as (send, check):
        send(execute, b"Org block running")
        send(cancel, b"Cancelled Org block", 2)
        send(mx("org-babel-stop-session"), b"Session not running")
        check(b"", doc)
    doc = "#+begin_src sh\nsleep 0.35; echo previous\n#+end_src\n"
    with editor(path, doc) as (send, check):
        send(execute, b"Org block running")
        send(b"X", b"Stale result discarded", 3)
        check(b"", "X" + doc)
    assert not (root / "denied").exists()
    print("Literal variables, result folds, disallowed code, session cancellation and stale results passed")
