# SPDX-License-Identifier: GPL-3.0-or-later
"""Edit a citation and its affixes at the same scalar as GNU Org."""
import os
from pathlib import Path
from tempfile import TemporaryDirectory
from editor_pty import editor, save, undo
from org_upstream import mx, reference_edits

cite = b"\x03\x18@"
cases = [
    ("Text |here", False, b"x,y\r", "Text [cite:@x; @y]|here"),
    ("[cite:@|one]", False, b"x\r", "[cite:|@x]"),
    ("[cite:|@one]", False, b"x\r", "[cite:|@x;@one]"),
    ("[cite:@one|]", False, b"x\r", "[cite:@one;@x|]"),
    ("[cite:@one; @|two]", False, b"x\r", "[cite:@one; |@x]"),
    ("[cite:@one; |@two]", False, b"x\r", "[cite:@one;@x; |@two]"),
    ("[cite:@one et|c.; @two]", False, b"x\r", "[cite:@one et|c.;@x; @two]"),
    ("[cite:@one; @two|]", False, b"x\r", "[cite:@one; @two;@x|]"),
    ("[cite:see @|one p. 2; @two]", False, b"x\r", "[cite:see |@x p. 2; @two]"),
    ("[cit|e:@one]", False, b"t\r", "[cit|e/t:@one]"),
    ("[cite:@one; @|two]", True, b"", "[cite:@one|]"),
    ("[cite:@|one; @two]", True, b"", "[cite:| @two]"),
    ("A [cite:@|one] B", True, b"", "A| B"),
    ("A [cite:@|one]", True, b"", "A|"),
    ("[cite:@|one]\nHi", True, b"", "|Hi"),
    ("|Hello", True, b"x,y\rt\r", "[cite/t:@x; @y]|Hello"),
]
with TemporaryDirectory() as td:
    root = Path(td)
    path = root/"paper.org"
    bib = root/"My library.bib"
    bib.write_text(r"""% @book{bad, title="Ignore me"}
@string{publisher = "Hello"}
@article{x, author = {Li, A}, year=2020,
  title=publisher # " " # {Nested {Org} Title}}
@book(y, author={王, 磊}, date="2025-03", title="中文书目")
@comment{Please ignore @book{other, title = {Test}}}
""")
    head = '#+bibliography: "My library.bib"\n'
    if "ORG_SOURCE" in os.environ:
        forms = []
        for raw, prefix, _, result in cases:
            arg = "'(4)" if prefix else "nil"
            forms.append((raw, f"""(funcall (org-cite-make-insert-processor
                (lambda (many) (if many '("x" "y") "x")) (lambda (_) "t"))
                (org-element-context) {arg})"""))
        expected = reference_edits(root, forms, "(require 'oc)")
        assert expected == [c[3] for c in cases],expected
    for raw, prefix, answer, result in cases:
        extra = f"""(import (cf extensions))
          (define-interactive (place-point ctx) "Jump to scalar"
            (ctx 'move {len(head)+raw.index("|")} #f) "Placed")
          (define-interactive (where-point ctx) "Current position"
            (let-values (((p m) (ctx 'selection))) (format "Position ~a!" p)))"""
        with editor(path,head+raw.replace("|",""),extra) as (send,check):
            send(mx("place-point"), b"Placed")
            send((b"\x15" if prefix else b"")+cite+answer+mx("where-point"),
                 f"Position {len(head)+result.index('|')}!".encode())
            check(b"",head+result.replace("|",""))
            check(undo,head+raw.replace("|",""))
    print("16 citation edits matched GNU Org 9.8.13, including point, prefix removal and affixes")

    with editor(path,head+"[cite:@y]\n") as (send,check):
        check(b"\x0e\x06\x03\x0f!",bib.read_text().replace("@book(y","!@book(y"),bib)
    with editor(path,head) as (send,check):
        check(b"\x1b>"+cite+b"hello nested\r",head+"[cite:@x]")
        check(undo+b"\x03\x18[x,y\r",head+"\\cite{x,y}")
        send(undo+b"\x18\x06My library.bib\r\x1b>@book{live, title={Unsaved}}\x18bpaper.org\r"+cite+b"live\r"+save,b"Saved")
        assert path.read_text() == head+"[cite:@live]",path.read_text()
        send(b"\x18bMy library.bib\r"+undo+save,b"Saved")
    csl = root/"refs.json"
    csl.write_text('[{"id":"p22","author":[{"family":"Yang"}],"title":"中文 {A}","issued":{"date-parts":[[2022,5]]}}]')
    header = "#+bibliography: refs.json\r\n"
    with editor(path,header) as (send,check):
        check(b"\x1b>"+cite+b"Yang 2022\r",header+"[cite:@p22]")
        check(b"\x01\x06\x03\x0f!",csl.read_text().replace('[{','[!{',1),csl)
    raw = (head+"Book [cite:@x] [cite/t:@y] [cite/n:@x]. = [cite:@x] =\n"
           "#+print_bibliography:\n* Hide :noexport:\n[cite:@missing]\n")
    bib.write_text(bib.read_text().replace("!@book","@book").replace("Nested",r"<b> \input{bad} Nested"))
    with editor(path,raw) as (send,check):
        send(b"\x03\x05hh",b"Exported")
        out = path.with_suffix(".html").read_text()
        assert "(Li 2020)" in out and "王 (2025-03)" in out and "[1]" in out, out
        assert "&lt;b&gt;" in out and "<b>" not in out and "missing" not in out, out
        send(b"\x03\x05ll",b"Exported")
        tex = path.with_suffix(".tex").read_text()
        assert r"\input" not in tex and r"\textbackslash{}input" in tex and "(Li 2020)" in tex,tex
    for contents, marker in [
        ('@book{x,title="a"}\n@book{x,title="b"}',b"Duplicate citation key"),
        ('@article{x,title={Missing}',b"Malformed BibTeX"),
    ]:
        bib.write_text(contents)
        with editor(path,head) as (send,check):
            send(b"\x1b>"+cite,marker)
            check(b"",head)
    with editor(path,"#+bibliography: https://example.invalid/data.bib\n") as (send,check):
        send(cite,b"Expected a local")
    with editor(path,"#+begin_example\n[cite:@x]\n#+end_example\n") as (send,check):
        send(b"\x0e"+cite,b"Cannot insert a citation in literal text")
    print("BibTeX strings, nested groups, CSL JSON, jumps, live buffers, CRLF, duplicate and literal guards passed")
