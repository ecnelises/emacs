# SPDX-License-Identifier: GPL-3.0-or-later
"""Run trusted fixtures only. There is no reliance on user profile or PATH."""
from pathlib import Path
from tempfile import TemporaryDirectory
from editor_pty import editor, save, undo, redo, cancel

babel = b"\x03\x16"
run = babel + b"eyes\r"
with TemporaryDirectory(prefix="Chez worker ") as tmp:
    root = Path(tmp)
    notes = root / "例.org"
    doc = '#+begin_src scheme\n(define x 42)\n(display "中文\\n")\n(* 2 x)\n#+end_src\n'
    old = "#+RESULTS:\n: OLD\n\n* TODO later\n"
    new = "#+RESULTS:\n: 中文\n: 84\n\n* TODO later\n"
    with editor(notes, doc + old) as (send, check):
        send(run, b"Updated Org results")
        check(b"", doc + new)
        check(undo, doc + old)
        check(redo, doc + new)
        send(babel + b"k", b"Removed Org results")
        check(b"", doc + "\n* TODO later\n")
        send(babel + b"tout.scm\r", b"Extracted source block")
        assert (root / "out.scm").read_text() == doc.split("\n", 1)[1].split("#+end_src")[0]
        send(babel + b"tout.scm\r", b"Destination exists")
    shell = '#+BEGIN_SRC sh\r\nprintf "hello\\n"\r\n#+END_SRC'
    with editor(notes, shell) as (send, check):
        send(run, b"Updated Org results")
        check(b"", shell + "\r\n\r\n#+RESULTS:\r\n: hello\r\n")
        check(undo, shell)
    for head, outcome in [("sh :eval never", b"Execution disabled by :eval"),
                          ("elisp", b"Unsupported block language")]:
        with editor(notes, f"#+begin_src {head}\ntouch no\n#+end_src") as (send, _):
            send(babel + b"e", outcome)
    with editor(notes, "#+begin_example\n#+begin_src sh\ntouch no\n#+end_src\n#+end_example") as (send, _):
        send(b"\x0e" + babel + b"e", b"Place point in a source block")
    with editor(notes, "#+begin_src sh\ntouch no\n#+end_src") as (send, _):
        send(babel + b"eno\r", b"Cancelled")
    assert not (root / "no").exists()
    with editor(notes, "#+begin_src sh\necho partial; exit 3\n#+end_src\n" + old) as (send, check):
        send(run, b"Block failed")
        check(b"", "#+begin_src sh\necho partial; exit 3\n#+end_src\n" + old)
    with editor(notes, "#+begin_src sh\nsleep 5; touch no\n#+end_src") as (send, check):
        send(run, b"Org block running")
        send(cancel, b"Cancelled Org block", 2)
        send(b"X" + save, b"Saved", 2)
    code = root / "example.scm"
    src = "(+ 21 21)\n"
    with editor(code, src) as (send, check):
        send(b"\x03ziyes\r", b"Inserted Scheme result")
        check(b"", "(+ 21 21)\n;; => 42\n")
        check(undo, src)
        send(b"\x03zz", b"chez>")
        send(b"(define n 570)\r", b"chez>")
        send(b"\x1d", b"Terminal hidden")
        send(b"\x03zz", b"chez>")
        send(b"(+ n 7)\r", b"577")
        send(b"(exit)\r", b"Shell exited")
    delay = """(editor-formatter! 'scheme "/bin/sh" "-c" "sleep 0.4; tr a-z A-Z")"""
    with editor(code, "slow", delay) as (send, check):
        send(b"\x03lf", b"Format running")
        send(b"X" + save, b"Saved")
        send(b"", b"Stale result discarded")
        check(b"", "Xslow")
        send(b"\x03lf", b"Format running")
        send(cancel, b"Cancelled Format")
        send(b"\x03lf", b"Formatted with")
        check(b"", "XSLOW")
        check(undo, "Xslow")
    print("Isolated Scheme eval, REPL, Org block results, stale output and C-g passed")
