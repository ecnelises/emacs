# SPDX-License-Identifier: GPL-3.0-or-later
"""Library of Babel snapshots and literal calls from Org documents."""
import os
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, undo
from org_upstream import mx, upstream

prefix = b"\x03\x16"
cc = b"\x03\x03"
mult = "#+name: mult\n#+begin_src python :var x=3 y=4\nreturn x * y\n#+end_src\n\n"
cases = [
    ("#+call: mult(2, 5)", "10"),
    ("#+call: mult(y=10)", "30"),
    ("#+name: answer\n#+call: mult(x=2) :results verbatim", "8"),
    ("Inline call_mult(y=6) done.", "18"),
    ("Inline call_mult[:var x=5](y=6)[:results verbatim] done.", "30"),
]


def at_call(raw):
    return b"\x06" * raw.index("call")


with TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    path = root / "calls.org"
    for call, value in cases:
        raw = mult + call + "\n"
        expected = (raw.replace(" done.", " {{{results(=" + value + "=)}}} done.") if call.startswith("Inline")
                    else raw + "\n#+RESULTS:" + (" answer" if "answer" in call else "") + "\n: " + value + "\n")
        if "ORG_SOURCE" in os.environ:
            actual = upstream(root, raw, r"""(require 'ob-python) (require 'ob-lob) (search-forward "call")
                (let ((org-babel-python-command "python3") (org-confirm-babel-evaluate nil))
                  (org-babel-lob-execute-maybe)) (princ (buffer-string))""")
            assert actual == expected, (actual, expected)
        with editor(path, raw) as (send, check):
            send(at_call(raw) + cc, b"Execute python call mult")
            send(b"yes\r", b"Updated Org results")
            check(b"", expected)
            send(mx("org-babel-execute-maybe") + b"yes\r", b"Updated Org results")
            check(b"", expected)
    print(f"Named, positional and inline calls matched for {len(cases)} documents")

    library = root / "functions.org"
    library.write_text(mult + "#+name: hidden\n#+begin_src sh :eval never\ntouch side-effect\n#+end_src\n")
    raw = "#+call: mult(4,8)\n"
    ingest = prefix + b"ifunctions.org\r"
    with editor(path, raw) as (send, check):
        send(cc, b"Unknown Babel block")
        send(ingest, b"Loaded 2 named blocks")
        assert not (root / "side-effect").exists()
        library.write_text(mult.replace("x * y", "x + y"))
        send(cc, b"functions.org locally with your account?")
        send(b"yes\r", b"Updated Org results")
        check(b"", raw + "\n#+RESULTS:\n: 32\n")
        check(undo, raw)
        send(ingest, b"Loaded 1 named blocks")
        send(cc + b"yes\r", b"Updated Org results")
        check(b"", raw + "\n#+RESULTS:\n: 12\n")
        send(mx("org-babel-lob-clear"), b"Cleared Library of Babel")
        send(cc, b"Unknown Babel block")
    print("Ingestion, snapshot isolation, re-ingestion and clear passed")

    raw = ("#+call: mult(x=8,y=3)\n\nSecond call_mult(7,5).\n"
           "Examples =call_unknown(x=1)= and [[id:remote][call_unknown()]].\n")
    with editor(path, raw) as (send, check):
        send(ingest, b"Loaded 1 named blocks")
        send(prefix + b"byes\ryes\r", b"Updated 2 Org results")
        check(b"", raw.replace("\n\n", "\n\n#+RESULTS:\n: 11\n\n").replace("(7,5).", "(7,5) {{{results(=12=)}}}."))
        check(undo, raw)
    danger = "#+name: disabled\n#+begin_src sh :eval never\ntouch side-effect\n#+end_src\n\n"
    triples = [
        (danger + "#+call: disabled() :eval yes\n", b"Execution disabled by :eval"),
        (mult + "#+call: mult(x=3,x=4)\n", b"Empty or duplicate call argument"),
        (mult + "#+call: mult(2,3,4)\n", b"Too many positional arguments"),
        (mult + "#+call: mult(x=other())\n", b"Expected a literal or named table"),
        (mult * 2 + "#+call: mult()\n", b"Ambiguous source block name"),
    ]
    for raw, marker in triples:
        with editor(path, raw) as (send, check):
            send(at_call(raw) + cc, marker)
            check(b"", raw)
            assert not (root / "side-effect").exists()
    print("Batch ordering, quoting, disabled definitions, literal-only parameters and duplicate guards passed")

    library.write_text(mult)
    call = "#+call: mult(5, 3)\n"
    with editor(path, call) as (send, check):
        send(b"\x18\x06functions.org\r", b"2/2")
        change = b"\x06" * mult.index("*") + b"\x04-"
        send(change + b"\x18bcalls.org\r", b"1/2")
        send(ingest, b"Loaded 1 named blocks")
        send(cc + b"yes\r", b"Updated Org results")
        check(b"", call + "\n#+RESULTS:\n: 2\n")
        assert library.read_text() == mult
        check(undo, call)
        send(b"\x18bfunctions.org\r", b"2/2")
        check(b"", mult.replace("x * y", "x - y"), library)
        check(undo * 2, mult, library)
    print("Already-open library uses unsaved contents without writing them")
