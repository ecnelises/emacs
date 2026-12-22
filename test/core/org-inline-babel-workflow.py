# SPDX-License-Identifier: GPL-3.0-or-later
"""Single and batch execution for confirmed inline source."""
import os
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, undo
from org_upstream import mx, upstream

prefix = b"\x03\x16"
cases = [
    ("Test src_python{return 6 * 7}.", "42"),
    ("Test src_python{6 * 7}.", "None"),
    ("Here src_ruby{6 * 7}.", "42"),
    ("Test src_sh{echo ok}!", "ok"),
    ("A src_python[:results output :var x=3]{print(2*x)} {{{results(=0=)}}} end", "6"),
    ("* 记录\n答案 src_python[:var a=5]{return {5: 20}[a]}。", "20"),
]


def result(x):
    return " {{{results(=" + x + "=)}}}"


with TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    path = root / "inline.org"
    for raw, value in cases:
        raw += "\n"
        clean = raw.replace(result("0"), "")
        a = raw.index("src_")
        b = clean.rindex("}") + 1
        expected = clean[:b] + result(value) + clean[b:]
        if "ORG_SOURCE" in os.environ:
            actual = upstream(root, raw, r"""(require 'ob-python) (require 'ob-ruby) (require 'ob-shell)
                (search-forward "src_")
                (let ((org-babel-python-command "python3") (org-confirm-babel-evaluate nil))
                  (org-babel-execute-src-block)) (princ (buffer-string))""")
            assert actual == expected, (actual, expected)
        with editor(path, raw) as (send, check):
            send(b"\x06"*a + b"\x03\x03yes\r", b"Updated Org results")
            check(b"", expected)
            send(prefix + b"eyes\r", b"Updated Org results")
            check(b"", expected)
            check(prefix + b"k", clean)
    print(f"Inline execution, replacement and removal matched for {len(cases)} cases")

    disabled = ("* Other\n# src_ruby{123}\n: src_ruby{12}\n"
                "[[https://example.org][src_ruby{120}]] ~src_ruby{121}~ =src_ruby{122}=\n"
                "#+begin_example\nsrc_ruby{123}\n#+end_example\n"
                "#+RESULTS:\n| src_ruby{125} |\n| src_ruby{126} |\n\n"
                "src_python[:eval never]{return 20}\n")
    raw = ("* Work\n#+begin_src python :session demo :results silent\nx = 21\n#+end_src\n"
           "Both src_python[:session demo]{2*x} and src_sh{echo hi}.\n") + disabled
    with editor(path, raw) as (send, check):
        send(prefix + b"byes\ryes\ryes\r", b"Updated 2 Org results")
        check(b"", raw.replace("2*x}", "2*x}" + result("42")).replace("echo hi}", "echo hi}" + result("hi")))
        check(undo, raw)
        send(b"\x1b>\x10" + prefix + b"e", b"Execution disabled by :eval")
        check(b"\x1b<" + mx("org-babel-execute-maybe"), raw)
    with editor(path, "src_python{return 8} after\n") as (send, check):
        send(prefix + b"j:var a=2\r", b"Added block header")
        check(b"", "src_python[:var a=2]{return 8} after\n")
        send(b"\x01" + mx("org-babel-expand-src-block-maybe"), b"Org block preview")
        send(b"q", b"Returned to Org")
        send(mx("org-babel-execute-src-block-maybe") + b"no\r", b"Cancelled")
    print("Mixed inline and standalone batches, session reuse, exclusions and cancellation passed")

    for raw, keys, expected in [
        ("src_sh{printf 'one\\ntwo\\n'}\n", b"eyes\r", b"Unsafe inline result"),
        ("src_python[:results list]{return [1,2]}\n", b"e", b"Use a scalar inline result"),
        ("src_python{return 3} {{{results(=bad)\n", b"e", b"Malformed inline results macro"),
    ]:
        with editor(path, raw) as (send, check):
            send(prefix + keys, expected)
            check(b"", raw)
    print("Inline boundaries and malformed output guard passed")
