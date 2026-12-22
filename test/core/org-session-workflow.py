# SPDX-License-Identifier: GPL-3.0-or-later
"""Use the PTY for both sides of the Org session and sub-editor."""
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, undo
from org_upstream import mx

prefix = b"\x03\x16"
console = prefix + b"\x1a"
code = prefix + b"z"
submit, abort, accept = b"\x03\x03", b"\x03\x0b", b"yes\r"
cases = [
    ("python", "x = 21", "x += 3", "x * 2", "print(x)", "1/0", b"ZeroDivisionError"),
    ("ruby", "x = 21", "x += 3", "x * 2", "puts x", "1/0", b"ZeroDivisionError"),
    ("sh", "x=21", "x=$((x+3))", "echo $((x*2))", "echo $x", "false", b"Exit 1"),
    ("scheme", "(define x 21)", "(set! x (+ x 3))", "(* x 2)", "(display x)", "(/ 1 0)", b"Exception"),
]


def block(lang, body):
    return f"#+begin_src {lang} :session live :results output\n{body}\n#+end_src\n"


def evaluate(send, expr, result=None):
    transcript = send(b"i" + expr.encode() + b"\r" + accept, b"Received reply from")
    if result:
        assert result in transcript, (expr, result, transcript[-800:])


with TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    path = root / "session.org"
    for lang, first, change, query, last, fault, marker in cases:
        doc = block(lang, first) + block(lang, last)
        with editor(path, doc) as (send, check):
            send(prefix + b"l" + accept, b"Session live loaded")
            send(console, b"Babel console " + lang.encode() + b":live")
            evaluate(send, change)
            evaluate(send, fault, marker)
            evaluate(send, query, b"48")
            send(b"q", b"Closed console")
            send(prefix + b"n" + submit + accept, b"Updated Org results")
            check(b"", doc + "\n#+RESULTS:\n: 24\n")
            check(undo, doc)
        print(lang, "shared state, error recovery and undo passed", flush=True)

    doc = block("python", "print(x * 2)")
    with editor(path, doc) as (send, check):
        send(console + b"no\r", b"Cancelled")
        send(mx("org-babel-pop-to-session") + accept, b"Babel console python:live")
        send(b"e", b"Babel input")
        send(b"x = 2" + submit + b"no\r", b"Cancelled")
        send(abort, b"Input discarded")
        evaluate(send, "x", b"NameError")
        send(b"e", b"Babel input")
        paste = b"\x1b[200~x = 21\nprint('multi', x)\x1b[201~"
        msg = send(paste + submit + accept, b"Received reply from")
        assert b"multi 21" in msg, msg[-800:]
        send(b"rprint\r", b"Babel input")
        send(submit + accept, b"Received reply from")
        send(b"g", b"Cleared transcript")
        send(b"r", b"Empty console history")
        evaluate(send, "x + 1", b"22")
        send(b"q" + submit + accept, b"Updated Org results")
        check(b"", doc + "\n#+RESULTS:\n: 42\n")
    print("Multiline input, confirmation, cancellation and history passed", flush=True)

    with editor(path, doc) as (send, check):
        send(code + accept, b"Edit source")
        send(console, b"Babel console python:live")
        evaluate(send, "x=14")
        send(b"\x03\x1a", b"Returned to source")
        send(mx("org-src-associate-babel-session"), b"Session beside source")
        send(b"\x1b<\x05\x02\x7f3\x03'", b"Org source edit finished")
        updated = block("python", "  print(x * 3)")
        check(b"", updated)
        send(submit + accept, b"Updated Org results")
        check(b"", updated + "\n#+RESULTS:\n: 42\n")
        check(undo * 2, doc)
    print("Code and console split, reassociation and parent undo passed", flush=True)

    with editor(path, doc) as (send, check):
        send(console + accept, b"Babel console python:live")
        evaluate(send, "x = 42")
        send(b"k", b"Closed block session")
        send(b"i" + b"x\r", b"Restart python:live")
        send(accept, b"NameError")
        send(b"", b"Received reply from")
        send(b"q", b"Closed console")
        check(b"", doc)
    for h, marker in [("", b"Add a named :session"), (":session no-run :eval never", b"Execution disabled by :eval")]:
        raw = doc.replace(":session live", h)
        with editor(path, raw) as (send, check):
            send(console, marker)
            check(b"", raw)
    print("Fresh sessions, stop/restart and disabled headers passed")

    raw = block("python", "raise RuntimeError('body ran')").replace(":session live", ":session live :var x=42")
    with editor(path, raw) as (send, check):
        send(b"\x15" + console + accept, b"Babel console python:live")
        evaluate(send, "x + 1", b"43")
        send(b"q", b"Closed console")
        send(b"\x15" + mx("org-babel-initiate-session") + accept, b"Session live prepared")
        send(b"\x1b[1;3B", b"Babel console python:live")
        evaluate(send, "x + 2", b"44")
        send(b"iimport time; time.sleep(5)\r" + accept, b"Babel console running")
        send(b"\x07", b"Cancelled Babel console")
        send(b"q", b"Closed console")
        send(mx("org-babel-stop-session"), b"Session not running")
        check(b"", raw)
    with editor(path, block("python", "x=21")) as (send, check):
        separate = root / "other.org"
        separate.write_text(doc)
        send(b"\x1b[1;3A" + accept, b"Session live loaded")
        send(b"\x18\x06other.org\r" + console + accept, b"Babel console python:live")
        evaluate(send, "x", b"NameError")
        send(b"q\x18bsession.org\r" + console, b"Babel console python:live")
        evaluate(send, "x+2", b"23")
        send(b"q", b"Closed console")
    print("Prefix variables, block Meta arrows, cancellation and source isolation passed")
