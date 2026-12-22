# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise actual exports with the embedded editor and optional TeX tools."""
import os
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory

from editor_pty import editor, undo
from org_upstream import mx, upstream

dispatch = b"\x03\x05"
data = r"""#+TITLE: 计划 & review
#+AUTHOR: A_B
#+OPTIONS: tags:nil todo:nil num:nil toc:nil
#+BEAMER_THEME: Madrid
#+LATEX_HEADER: \input{private}
Background
* Ignored
notselected
* TODO Slides :export:
Equation $\frac{a_1}{b^2} = \sqrt{5}$.
- *Important* example
- [[https://orgmode.org][Org]]
| A | B |
|---+---|
| 1 | 2 |
** Test
:PROPERTIES:
:BEAMER_ENV: alertblock
:END:
#+begin_src python :exports results
print("DoNotRun")
#+end_src
#+RESULTS:
: Existing
** Code
#+begin_src sh :exports code
echo CodeOnly
#+end_src
#+RESULTS:
: HiddenResult
** Both
#+begin_src python :exports both
print("PrintBoth")
#+end_src
#+RESULTS:
: ShowBoth
** None
#+begin_src sh :exports none
echo ForbiddenCode
#+end_src
#+RESULTS:
: ForbiddenResult
** COMMENT Comments
commentsprivate
** Private :noexport:
privatechild
"""
present = ["Slides", "Important", "Existing", "CodeOnly", "PrintBoth", "ShowBoth"]
absent = ["DoNotRun", "privatechild", "commentsprivate", "notselected", "HiddenResult",
          "ForbiddenCode", "ForbiddenResult", "Background"]


def verify(s):
    assert all(x in s for x in present) and not any(x in s for x in absent), s


with TemporaryDirectory(prefix="rev-export-") as tmp:
    root = Path(tmp)
    path = root / "slides.org"
    html, tex, pdf = (path.with_suffix(ext) for ext in (".html", ".tex", ".pdf"))
    if "ORG_SOURCE" in os.environ:
        # Inhibit execution and read the same pre-existing results on both sides.
        gnu = upstream(root, data, """(require 'ox-html)
          (let ((org-export-use-babel t) (org-confirm-babel-evaluate nil)
                (org-babel-default-header-args (cons '(:eval . "never-export") org-babel-default-header-args)))
            (princ (org-export-as 'html nil nil t)))""")
        verify(gnu)
    with editor(path, data) as (send, check):
        send(dispatch + b"hh", b"Exported")
        text = html.read_text()
        verify(text)
        assert "table-of-contents" not in text
        send(dispatch + b"ll", b"Exported")
        source = tex.read_text()
        verify(source)
        assert r"\documentclass{article}" in source and r"\section*{Slides}" in source
        assert r"$\frac{a_1}{b^2} = \sqrt{5}$" in source and r"\input" not in source
        assert r"\title{计划 \& review}" in source and r"\author{A\_B}" in source
        send(dispatch + b"lbyes\r", b"Exported")
        source = tex.read_text()
        verify(source)
        assert r"\begin{frame}" in source and r"\usetheme{Madrid}" in source
        assert r"\begin{alertblock}{Test}" in source and r"\end{alertblock}" in source
        assert source.count(r"\begin{frame}") == source.count(r"\end{frame}") == 2
        assert path.read_text() == data
    print("Org selection, exclusion, pre-existing Babel results, article and Beamer export passed")
    raw = r"""#+TITLE: Raw } \input{secret} %
#+BEAMER_THEME: \input
* Test
$\input{private}$ \(^^5cinput{private}\)
#+begin_src latex
\end{verbatim}\input{private}
#+end_src
"""
    with editor(path, raw) as (send, check):
        send(dispatch + b"lbyes\r", b"Exported")
        assert not any(x in tex.read_text() for x in (r"\input", "^^", r"\end{verbatim}"))
    with editor(path, "Hi *world*") as (send, check):
        check(b"\x18h" + mx("org-html-convert-region-to-html"), "<p>Hi <strong>world</strong></p>\n")
        check(undo, "Hi *world*")
    print("TeX input isolation and reversible region conversion passed")
    if shutil.which("xelatex") and shutil.which("kpsewhich") and all(
            subprocess.run(["kpsewhich", f], capture_output=True).returncode == 0 for f in ("xeCJK.sty", "beamer.cls")):
        with editor(path, data, PATH=os.environ["PATH"]) as (send, check):
            send(dispatch + b"lp", b"Exported", 90)
            first = pdf.read_bytes()
            assert first.startswith(b"%PDF") and b"%%EOF" in first
            send(dispatch + b"lPno\r", b"Cancelled")
            assert pdf.read_bytes() == first
            send(dispatch + b"lPyes\r", b"Exported", 90)
            slides = pdf.read_bytes()
            assert slides.startswith(b"%PDF") and b"%%EOF" in slides and slides != first
        with editor(path, "* Bad\n$\\frac{1}$\n", PATH=os.environ["PATH"]) as (send, check):
            send(dispatch + b"lpyes\r", b"xelatex failed", 90)
            assert pdf.read_bytes() == slides
        print("Article and slide PDF generation, overwrite refusal and compiler failure passed")

with TemporaryDirectory(prefix="rev-site-") as tmp:
    root = Path(tmp).resolve()
    base, site, static = root / "docs", root / "site", root / "static"
    base.mkdir()
    static.mkdir()
    (base / "guide").mkdir()
    (base / "guide" / "two.org").write_text("* 二\nSecond\n")
    (base / "private.org").write_text("* Secret\n")
    (base / ".hidden.org").write_text("hidden")
    (base / "symlink.org").symlink_to(base / "private.org")
    (static / "img.png").write_bytes(bytes(range(256)))
    (static / "styles.css").write_text("body {}")
    (static / "not.an.image").write_text("Not for publication")
    path = base / "one.org"
    config = rf"""(import (cf extensions))
      (set-default! 'org-publish-project-alist
      '(("docs" :base-directory "{base}" :publishing-directory "{site}"
                :recursive #t :exclude "^private" :publishing-function org-html-publish-to-html :with-toc #f)
        ("assets" :base-directory "{static}" :publishing-directory "{site}"
                  :base-extension "png\\|css" :publishing-function org-publish-attachment)
        ("site" :components ("docs" "assets"))))"""
    body = "* One\n[[file:guide/two.org][Next]]\n"
    with editor(path, body, config) as (send, check):
        send(dispatch + b"Pfno\r", b"Cancelled")
        assert not site.exists()
        send(b"\x1b>Unsaved" + dispatch + b"Pfyes\r", b"Published 1 files")
        first = site / "one.html"
        assert "Unsaved" in first.read_text() and path.read_text() == body
        assert "table-of-contents" not in first.read_text() and 'href="guide/two.html"' in first.read_text()
        assert not (site / "guide").exists()
        send(dispatch + b"Ppyes\r", b"Published 1 files, 1 unchanged")
        assert "Second" in (site / "guide" / "two.html").read_text()
        assert sorted(x.name for x in site.iterdir()) == ["guide", "one.html"]
        send(dispatch + b"Pxsite\ryes\r", b"Published 2 files, 2 unchanged")
        assert (site / "img.png").read_bytes() == bytes(range(256))
        assert (site / "styles.css").read_text() == "body {}" and not (site / "not.an.image").exists()
        send(dispatch + b"Payes\r", b"Published 0 files, 4 unchanged")
        check(b"", body + "Unsaved")
        outside = root / "outside"
        outside.mkdir()
        (outside / "deep").mkdir()
        (site / "zz").symlink_to(outside)
        (base / "zz" / "deep").mkdir(parents=True)
        (base / "zz" / "deep" / "escape.org").write_text("blocked")
        (base / "new.org").write_text("* New")
        send(dispatch + b"Ppyes\r", b"Symlink in publishing destination")
        assert not (site / "new.html").exists()
        assert not (outside / "deep" / "escape.html").exists()
    print("Publishing live content, recursion, components, attachments and path checks passed")

with TemporaryDirectory(prefix="rev-export-scope-") as tmp:
    root = Path(tmp)
    path = root / "notes.org"
    html, pdf = path.with_suffix(".html"), path.with_suffix(".pdf")
    body = """#+TITLE: Book
#+STARTUP: overview
* First
:PROPERTIES:
:EXPORT_TITLE: First chapter
:END:
Intro
** Inside
Body
* Second
Rest
"""
    with editor(path, body) as (send, check):
        send(dispatch + b"\x16hh", b"Exported")
        visible = html.read_text()
        assert "First" in visible and "Second" in visible and "Inside" not in visible and "Intro" not in visible
        send(b"\x0e\x0e" + dispatch + b"\x13hhyes\r", b"Exported")
        subtree = html.read_text()
        assert "<title>First chapter</title>" in subtree and "Second" not in subtree and "Body" in subtree, subtree
        send(dispatch + b"\x02hhyes\r", b"Exported")
        fragment = html.read_text()
        assert "Second" in fragment and "Inside" in fragment and "<html>" not in fragment and "Book" not in fragment
    print("Visible-only, subtree property and body-only scope passed")
    # Deterministic race tests run without a system TeX installation.
    fake = root / "xelatex"
    fake.write_text("#!/bin/sh\nsleep 0.16\nprintf '%%PDF-stub' > document.pdf\n")
    fake.chmod(0o700)
    pdf.write_bytes(b"before")
    with editor(path, body, PATH=tmp + ":/usr/bin:/bin") as (send, check):
        send(dispatch + b"lpyes\r", b"Org PDF running")
        pdf.write_bytes(b"modified on disk")
        send(b"", b"file changed on disk")
        assert pdf.read_bytes() == b"modified on disk"
        send(dispatch + b"lpyes\r", b"Org PDF running")
        send(b"x", b"Stale result discarded")
        assert pdf.read_bytes() == b"modified on disk"
        check(undo, body)
    print("Pending PDF rejected after source or destination changes")
