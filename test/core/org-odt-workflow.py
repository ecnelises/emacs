# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise the export stack, scoped options and optional ODF converter."""
import os
from pathlib import Path
from tempfile import TemporaryDirectory
from xml.etree import ElementTree as ET
from zipfile import ZipFile, ZIP_STORED

from editor_pty import editor, undo
from org_upstream import mx, upstream

dispatch = b"\x03\x05"
raw = r"""#+TITLE: 总结 & Review
#+AUTHOR: 王
#+OPTIONS: toc:nil
* TODO Plans :work:
:PROPERTIES:
:EXPORT_TITLE: Revised
:EXPORT_OPTIONS: author:nil tags:nil todo:nil
:END:
First paragraph
- List item
- Next item
| A | B |
|---+---|
| 1 | 2 |
** Notes
#+begin_src python :exports results
print("DontExecute")
#+end_src
#+RESULTS:
: OldResults
* COMMENT Hidden
ExcludedBody
* Private :noexport:
NeverPrinted
"""


def inspect(path, title=True):
    with ZipFile(path) as z:
        first = z.infolist()[0]
        assert first.filename == "mimetype" and first.compress_type == ZIP_STORED
        assert z.read("mimetype") == b"application/vnd.oasis.opendocument.text"
        ET.fromstring(z.read("META-INF/manifest.xml"))
        root = ET.fromstring(z.read("content.xml"))
        text = "".join(root.itertext())
        assert root.find(".//{*}table") is not None
        assert root.find(".//{*}list") is not None
        assert root.find(".//{*}h") is not None
        if title:
            meta = "".join(ET.fromstring(z.read("meta.xml")).itertext())
            assert "总结" in text or "总结" in meta, text
        for value in ["Plans", "First paragraph", "List item", "Notes", "OldResults"]:
            assert value in text, (value, text)
        for value in ["DontExecute", "ExcludedBody", "NeverPrinted"]:
            assert value not in text, (value, text)
        return text


pandoc = next((str(Path(prefix) / "pandoc") for prefix in
               ("/opt/homebrew/bin", "/usr/local/bin", "/usr/bin") if (Path(prefix) / "pandoc").is_file()), None)
with TemporaryDirectory(prefix="rev-odt-") as tmp:
    root = Path(tmp)
    path = root / "report.org"
    html, odt = path.with_suffix(".html"), path.with_suffix(".odt")
    if "ORG_SOURCE" in os.environ:
        upstream(root, raw, """
          (setq org-odt-data-dir (expand-file-name "etc/" (getenv "ORG_SOURCE")))
          (require 'ox-odt)
          (setq buffer-file-name (expand-file-name "reference.org"))
          (let ((org-export-use-babel t) (org-confirm-babel-evaluate nil)
                (org-babel-default-header-args (cons '(:eval . "never-export") org-babel-default-header-args)))
            (org-odt-export-to-odt))""")
        inspect(root / "reference.odt")
        print("Checked GNU ELPA Org 9.8.13 ODT structure and exclusions")
    with editor(path, raw) as (send, check):
        send(dispatch + b"hh", b"Exported")
        # Unchanged rows (including First paragraph) need no terminal repaint.
        send(dispatch + b"mM", b"# TODO Plans :work:")
        send(b"q" + dispatch + b"&", b"Org Export Stack")
        send(b"v", b"First paragraph")
        send(b"qd", b"report.html")
        html.write_text("external")
        send(b"g", b"Changed")
        send(b"\r", b"changed since export")
        send(b"C", b"No exports yet")
        assert html.read_text() == "external"
        send(b"q\x0e\x0e\x0e" + dispatch + b"\x13hhyes\r", b"Exported")
        body = html.read_text()
        assert "<title>Revised</title>" in body and "王" not in body and ":work:" not in body
        assert "TODO" not in body and "Notes" in body
    print("Export stack snapshots, deletion, stale files, refresh and scoped options passed")
    with editor(path, "* 示例\r\nBody\r\n") as (send, check):
        check(dispatch + b"#html\r", "#+description: \r\n#+keywords: \r\n#+options: toc:3\r\n* 示例\r\nBody\r\n")
        check(undo, "* 示例\r\nBody\r\n")
        check(dispatch + b"\x13#beamer\r", "* 示例\r\n:PROPERTIES:\r\n:EXPORT_BEAMER_THEME: default\r\n"
              ":EXPORT_OPTIONS: H:1 toc:nil\r\n:END:\r\nBody\r\n")
        check(undo, "* 示例\r\nBody\r\n")
    print("Backend templates, subtree properties, CRLF and undo passed")
    with editor(path, raw) as (send, check):
        if not pandoc:
            send(dispatch + b"oo", b"requires Pandoc")
            assert not odt.exists()
            print("OpenDocument converter unavailable, checked missing dependency handling")
            raise SystemExit(0)
        send(dispatch + b"oo", b"Exported", 12)
        text = inspect(odt)
        assert text.count("总结") == 1, text
        send(dispatch + b"oono\r", b"Cancelled")
        send(mx("org-odt-convert") + os.fsencode(odt) + b"\rdocx\r", b"Exported", 12)
        docx = odt.with_suffix(".docx")
        send(mx("org-odt-convert") + os.fsencode(docx) + b"\rtxt\r", b"Exported", 12)
        assert "First paragraph" in docx.with_suffix(".txt").read_text()
        send(mx("org-create-math-formula") + b"$x^2$\r", b"msup", 12)
        formula = root / "formula.odf"
        send(b"q" + mx("org-odt-export-as-odf") + b"\\frac{1}{2}\r" + os.fsencode(formula) + b"\r",
             b"Exported", 12)
        with ZipFile(formula) as z:
            assert z.read("mimetype") == b"application/vnd.oasis.opendocument.formula"
            assert z.infolist()[0].compress_type == ZIP_STORED
            assert ET.fromstring(z.read("content.xml")).find(".//{*}mfrac") is not None
        send(mx("org-odt-export-as-odf") + b"\\input{file}\r", b"Unsupported LaTeX")
        send(dispatch + b"&", b"formula.odf")
        send(b"q", b"Plans")
        assert path.read_text() == raw
    with editor(path, "Equation $x^2 + y^2 = 1$.\n") as (send, check):
        send(dispatch + b"ooyes\r", b"Exported", 12)
        with ZipFile(odt) as z:
            assert any(x.startswith("Formula-") for x in z.namelist())
        before = odt.read_bytes()
        send(dispatch + b"ooyes\rX", b"Stale result", 12)
        assert odt.read_bytes() == before
        check(undo, "Equation $x^2 + y^2 = 1$.\n")
        broken = root / "broken.odt"
        broken.write_bytes(b"invalid")
        send(mx("org-odt-convert") + os.fsencode(broken) + b"\rtxt\r", b"unsupported document", 12)
        assert not broken.with_suffix(".txt").exists()
    print("ODT package, DOCX round trip, formulas, failed inputs, overwrite refusal and stale edits passed")
