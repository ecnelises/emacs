# SPDX-License-Identifier: GPL-3.0-or-later
"""Org 9.8.13 examples. Optionally repeat the GNU Emacs side of the comparison."""
import json
import os
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory

from editor_pty import editor, undo, cancel, save

tables = [
    ("| n | price | amount |\n|---+---+---|\n| 3 | 9.99 | |\n| 5 | 4 | |\n",
     "$3=$1*$2;%.2f",
     "| n | price | amount |\n|---+-------+--------|\n| 3 |  9.99 |  29.97 |\n| 5 |     4 |  20.00 |\n"),
    ("| A | B |\n| 1 | 2 |\n| 3 | 4 |\n|---+---|\n| total | |\n",
     "@>$2=vsum(@2$2..@-1$2)",
     "|     A | B |\n|     1 | 2 |\n|     3 | 4 |\n|-------+---|\n| total | 6 |\n"),
    ("#+CONSTANTS: rate=1.5\n| 4 | |\n| 6 | |\n", "$2=$1*$rate",
     "#+CONSTANTS: rate=1.5\n| 4 | 6. |\n| 6 | 9. |\n"),
    ("| 3 | | |\n| 5 | | |\n", "$2=$1^2::$3=$2/3",
     "| 3 |  9 |         3 |\n| 5 | 25 | 8.3333333 |\n"),
]


def gnu_emacs(home, text):
    reference = Path(os.environ["ORG_SOURCE"]).resolve()
    expr = r"""(progn
      (require 'org)
      (unless (and (string= (org-version) "9.8.13")
                   (file-in-directory-p (locate-library "org") (getenv "ORG_SOURCE")))
        (error "Load GNU ELPA Org 9.8.13 from ORG_SOURCE"))
      (with-temp-buffer
        (insert %s)
        (org-mode)
        (goto-char (point-min))
        (search-forward "|")
        (org-table-recalculate t)
        (princ (buffer-string))))""" % json.dumps(text)
    return subprocess.check_output(
        [os.environ.get("GNU_EMACS", "emacs"), "-Q", "--batch", "-L", reference, "--eval", expr],
        env=dict(os.environ, HOME=home, ORG_SOURCE=str(reference)), text=True)


with TemporaryDirectory() as t:
    path = Path(t) / "example.org"
    for table, formula, result in tables:
        suffix = "#+TBLFM: " + formula + "\n"
        original, expected = table + suffix, result + suffix
        if "ORG_SOURCE" in os.environ:
            upstream = gnu_emacs(t, original)
            assert upstream == expected, (upstream, expected)
        with editor(path, original) as (send, check):
            send(b"\x1b>\x10\x03\x03", b"Table recalculated")
            check(b"", expected)
            check(undo, original)
    extra = """(import (cf extensions))
    (set-default! 'org-table-formula-constants '(("scale" 1 100)))"""
    for mode, number in [("constcgs", "300"), ("constcgs constSI", "3")]:
        original = f"#+STARTUP: {mode}\r\n| 3 | |\r\n| 4 | |\r\n#+TBLFM: $2=$1*$scale"
        with editor(path, original, extra) as (send, check):
            send(b"\x0e\x03*", b"Table recalculated")
            check(b"", original.replace("3 | |", "3 | " + number + " |").replace("4 | |", "4 | " + " " * len(number) + " |"))
            check(undo, original)
    for formula, message in [("$2=4/$1", b"Division by zero"), ("$2=$3", b"out of bounds"),
                             ("$2='(message \"bad\")", b"numeric table value")]:
        original = "| 1 | |\n| 0 | |\n#+TBLFM: " + formula + "\n"
        with editor(path, original) as (send, check):
            send(b"\x15\x03*", message)
            check(b"", original)
    print("Table formulas, numeric formats, constants, failure atomicity and undo passed")

    doc = "#+STARTUP: beamer logdrawer\n* A :work:\n* B\n"
    env = doc.replace(":work:", ":work:B_alertblock:\n:PROPERTIES:\n:BEAMER_ENV: alertblock\n:END:")
    with editor(path, doc) as (send, check):
        send(b"\x0e\x03\x02", b"Beamer environment")
        send(b"alertblock\r", b"Beamer properties updated")
        check(b"", env)
        send(b"\x03\x02againframe\r", b"Frame reference")
        send(cancel, b"cancelled")
        check(b"", env)
        send(b"\x03\x1a", b"Log note")
        send(b"Works\r", b"Note added")
        send(save, b"Saved")
        assert re.fullmatch(re.escape(env[:-4]) + r":LOGBOOK:\n- Note taken on \[.*?\] \\\\\n  Works\n:END:\n\* B\n",
                            path.read_text()), path.read_text()
        check(undo, env)
        check(undo, doc)
        send(b"\x1bxorg-beamer-mode\r", b"org-beamer-mode off")
        send(b"\x1b>\x03\x02", b"2:1")
    extra = "(import (cf extensions)) (set-default! 'org-tag-persistent-alist '(\"remote\"))"
    for line in ["", "noptag"]:
        doc = "#+STARTUP: " + line + "\n#+TAGS: here(h) 外出(w)\n* Test :org:\n"
        with editor(path, doc, extra) as (send, check):
            send(b"\x0e\x0e\x03\x11", b"Toggle tag")
            check(b"\r", doc.replace(":org:", ":org:" + ("here:" if line else "remote:")))
            check(undo, doc)
    print("Beamer, notes and persistent tags passed")

    doc = "#+TODO: TODO(t) WAIT(w@/!) | DONE(d!)\n#+STARTUP: lognotedone logdrawer\n* TODO One\nBody\n"
    with editor(path, doc) as (send, check):
        send(b"\x0e\x0e\x03\x14w", b"Log note")
        send(b"Example\r" + save, b"Saved")
        waiting = path.read_text()
        assert '* WAIT One\n:LOGBOOK:\n- State "WAIT"       from "TODO"' in waiting
        assert "  Example\n:END:\nBody" in waiting
        send(b"\x03\x14d" + save, b"Saved")
        done = path.read_text()
        assert "* DONE One\nCLOSED: [" in done and '- State "DONE"       from "WAIT"' in done
        assert done.count("- State") == 2 and "CLOSING NOTE" not in done
        check(undo, waiting)
        check(undo, doc)
    local = doc.replace("* TODO", "* Parent\n:PROPERTIES:\n:LOGGING: nil\n:END:\n** TODO")
    with editor(path, local) as (send, check):
        check(b"\x1b>\x03\x14w\x03\x14d", local.replace("** TODO One", "** DONE One"))
    print("Keyword log actions, precedence and inherited LOGGING passed")

    doc = r"""#+STARTUP: latexpreview entitiespretty
* Math
$E=mc^2$ and \(\alpha_i + \frac{a}{b} = \sqrt{x}\)
$\unknown{file}$ =\alpha= $x_{12}$ $$a^2+b^2=c^2$$
#+begin_src latex
$a^2$
#+end_src
"""
    with editor(path,doc) as (send,check):
        initial = send(b"\x03;s", b"Syntax colors off").decode()
        assert r"$\unknown{file}$ =\alpha= x₁₂ a²+b²=c²" in initial and "$a^2$" in initial
        assert b"$E=mc^2$" in send(b"\x03\x18\x0c", b"Math previews off")
        assert "E=mc² and αᵢ + a⁄b = √x" in send(b"\x03\x18\x0c", b"Math previews on").decode()
        send(b"\x03\x18\\", b"Pretty entities off")
        check(b"", doc)
    print("Math preview, source fallback and raw text passed")

    document = """#+TITLE: 我的 <Week> & 東京
#+AUTHOR: User
#+OPTIONS: tags:nil todo:nil
* TODO First :work:
:PROPERTIES:
:CUSTOM_ID: abc
:END:
- [X] Foo *bold*
- [[https://orgmode.org][Org]]
| A | B |
|---+---|
| 1 | 2 |
#+begin_src sh
echo <hello>
touch should-not-exist
#+end_src
#+begin_comment
secret
#+end_comment
* COMMENT Excluded
** Child
secret
* Private :noexport:
secret
* Last
[[javascript:sample][Only the label]]
Body
"""
    with editor(path, document) as (send, check):
        dispatch = b"\x03\x05"
        send(dispatch + b"hH", b"<h1>")
        assert not path.with_suffix(".html").exists()
        send(b"q", b"example.org")
        send(b"\x1b>Added", b"Added")
        for key, ext in [(b"hh", ".html"), (b"mm", ".md"), (b"tu", ".txt")]:
            send(dispatch + key, b"Exported")
            result = path.with_suffix(ext).read_text()
            assert "Added" in result and "secret" not in result and ":work:" not in result
            assert "Only the label" in result and "javascript:" not in result
            assert "Excluded" not in result and "Private" not in result and ":PROPERTIES:" not in result
            assert "TODO" not in result and "First" in result and "touch should-not-exist" in result
        html = path.with_suffix(".html")
        source = html.read_text()
        assert '<h2 id="abc">First</h2>' in source and "<th>A</th>" in source
        assert "<strong>bold</strong>" in source and '<a href="https://orgmode.org">Org</a>' in source
        assert "&lt;Week&gt; &amp; 東京" in source and "echo &lt;hello&gt;" in source
        md = path.with_suffix(".md").read_text()
        assert "Foo **bold**" in md and "[Org](https://orgmode.org)" in md and "| --- | --- |" in md
        assert path.read_text() == document and not (path.parent / "should-not-exist").exists()
        send(b"!" + dispatch + b"hh", b"Type yes")
        send(b"no\r", b"Cancelled")
        assert html.read_text() == source
        send(b"\x1bxorg-html-export-to-html\ryes\r", b"Exported")
        assert "Added!" in html.read_text()
        check(b"", document + "Added!")
    print("Org export page, save, source preservation and replacement confirmation passed")
