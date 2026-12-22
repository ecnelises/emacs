# SPDX-License-Identifier: GPL-3.0-or-later
"""Paired link navigation, inverse edits and target validation."""
from pathlib import Path
from tempfile import TemporaryDirectory
import os

from editor_pty import editor, save, undo, redo
from org_upstream import mx, upstream

tangle = b"\x03\x16t"
jump = mx("org-babel-tangle-jump-to-org")
clean = mx("org-babel-tangle-clean")
reverse = mx("org-babel-detangle")
apply = b"\x03\x03"
source = """#+begin_src python :tangle out.py :comments link
print(1)
#+end_src
* TODO Foo :dev:
some notes.
#+name: greeting
#+begin_src python :tangle out.py :comments link
  print('中文')
#+end_src
#+begin_src python :tangle out.py :comments link
  print(3)
#+end_src
* Bar
Intro
#+begin_src sh :tangle out.sh :comments both
echo ok
#+end_src
"""
py = """# [[file:note.org::+begin_src python :tangle out.py :comments link][No heading:1]]
print(1)
# No heading:1 ends here

# [[file:note.org::greeting][greeting]]
print('中文')
# greeting ends here

# [[file:note.org::*Foo][Foo:2]]
print(3)
# Foo:2 ends here
"""
sh = """# Bar
# Intro

# [[file:note.org::*Bar][Bar:1]]
echo ok
# Bar:1 ends here
"""
with TemporaryDirectory(prefix="rev-tangle-") as tmp:
    root = Path(tmp)
    note, output = root/"note.org", root/"out.py"
    if "ORG_SOURCE" in os.environ:
        upstream_notes = r"""
          (require 'ob-tangle)
          (let ((src (expand-file-name "note.org")))
            (write-region (point-min) (point-max) src nil 'silent)
            (find-file src)
            (org-babel-tangle)
            (dolist (file '("out.py" "out.sh"))
              (with-temp-buffer (insert-file-contents file) (princ (buffer-string)))
              (delete-file file)))"""
        actual = upstream(root, source, upstream_notes)
        assert actual == py+sh, (actual, py+sh)
    with editor(note, source) as (send, check):
        send(tangle+b"yes\ryes\r", b"Tangled 4 blocks to 2 files")
        assert output.read_text() == py, output.read_text()
        assert (root/"out.sh").read_text() == sh
    with editor(output, py) as (send, check):
        check(b"\x0e\x01\x06\x06"+jump+b"!", source.replace("print(1)", "pr!int(1)"), note)
        check(undo, source, note)
        send(b"\x03&", b"Previous Org position")
        check(clean, "print(1)\n\nprint('中文')\n\nprint(3)\n")
        check(undo, py)
        send(reverse, b"No changed source blocks")
    changed = py.replace("(1)", "(20)").replace("'中文'", "'语🙂'").replace("print(3)", "* value\n#+end_src")
    updated = source.replace("(1)", "(20)").replace("'中文'", "'语🙂'").replace("  print(3)", "  ,* value\n  ,#+end_src")
    crlf = lambda s: s.replace("\n", "\r\n")
    note.write_bytes(crlf(source).encode())
    with editor(output, changed) as (send, check):
        preview = send(reverse, b"Review detangle")
        assert b"+print(20)" in preview and "语🙂".encode() in preview, preview[-800:]
        send(b"n", b"Proposed change")
        send(b"q", b"Detangle cancelled")
        assert note.read_bytes() == crlf(source).encode()
        send(reverse+apply, b"Detangled to 1 Org buffers")
        assert note.read_bytes() == crlf(source).encode()
        check(b"", crlf(updated), note)
        check(undo, crlf(source), note)
        check(redo, crlf(updated), note)
        assert output.read_text() == changed
    note.write_text(source)
    with editor(output, changed) as (send, check):
        send(reverse, b"Review detangle")
        note.write_text("changed externally\n")
        send(apply, b"File changed during review")
        send(b"q", b"Detangle cancelled")
        assert note.read_text() == "changed externally\n"
    note.write_text(source)
    for bad, message in [
        (changed.replace("# greeting ends here", ""), b"Nested or unclosed"),
        (changed.replace("greeting][greeting", "missing][greeting"), b"Stale or ambiguous"),
        (changed.replace("note.org::", "/tmp/no.org::"), b"Expected a relative link"),
        (changed.replace("note.org::", "fake.txt::"), b"Expected a relative link"),
        (changed+changed, b"Repeated reference"),
    ]:
        with editor(output, bad) as (send, check):
            send(reverse, message)
            assert note.read_text() == source
    with editor(root/"different.py", changed) as (send, check):
        send(reverse, b"Block does not tangle")
    with editor(output, "# [[file:note.org][just a link]]\necho\n") as (send, check):
        send(clean, b"No paired tangle links")
    print("Tangle source links, exact generated files, multi-block review, cancellation and stale rejection passed")
    folder = root/"child"
    folder.mkdir()
    doc = ("* COMMENT Skipped\n** Descendant\n"
           "#+begin_src C :tangle child/out.c :comments link\nint bad;\n#+end_src\n"
           "* Archived :ARCHIVE:\n#+begin_src C :tangle child/out.c\nint old;\n#+end_src\n"
           "* Active\n#+begin_src C :tangle child/out.c :comments link\nint x;\n#+end_src\n")
    c = "/* [[file:../note.org::*Active][Active:1]] */\nint x;\n/* Active:1 ends here */\n"
    with editor(note, doc) as (send, check):
        send(tangle+b"yes\r", b"Tangled 1 blocks to 1 files")
        assert (folder/"out.c").read_text() == c
    with editor(folder/"out.c", c.replace("int x", "int z")) as (send, check):
        check(reverse+apply, doc.replace("int x", "int z"), note)
    doc = ("#+name: in\n#+begin_src python\nn = 1\n#+end_src\n"
           "#+name: out\n#+begin_src python :tangle out.py :comments link :noweb yes\n<<in>>\n#+end_src\n")
    with editor(note, doc) as (send, check):
        send(tangle+b"yes\r", b"Tangled 1 blocks to 1 files")
    with editor(output, output.read_text().replace("n = 1", "n = 2")) as (send, check):
        send(reverse, b"Cannot reverse an expanded noweb block")
    print("Nested output, C syntax, excluded trees and noweb protection passed")

    # A generated file can include blocks from multiple Org documents.
    # All sources must still agree with the original snapshot at commit.
    def original(n):
        return (f"#+name: part{n}\n#+begin_src python :tangle out.py :comments link\n"
                f"print({n})\n#+end_src\n")
    def generated(n):
        return (f"# [[file:{n}.org::part{n}][part{n}]]\nprint({n*10})\n# part{n} ends here\n")
    files = [root/"1.org", root/"2.org"]
    for n, path in enumerate(files, 1):
        path.write_text(original(n))
    with editor(output, generated(1)+generated(2)) as (send, check):
        send(reverse, b"Review detangle")
        files[1].write_text(original(2)+"new\n")
        send(apply, b"File changed during review")
        send(b"q", b"Detangle cancelled")
        assert files[0].read_text() == original(1)
    files[1].write_text(original(2))
    with editor(output, generated(1)+generated(2)) as (send, check):
        send(reverse+apply, b"Detangled to 2 Org buffers")
        send(b"\x15\x18s", b"Saved")
        for n, path in enumerate(files, 1):
            assert path.read_text() == original(n).replace(f"({n})", f"({n*10})")
        send(undo+b"\x15\x18s", b"Saved")
        assert all(path.read_text() == original(n) for n, path in enumerate(files, 1))
    with editor(note, original(1)) as (send, check):
        send(b"\x0e\x0e\x01# "+mx("org-babel-tangle-file")+bytes(note)+b"\ryes\r", b"Tangled 1 blocks")
        assert "# print(1)" in output.read_text()
        check(undo, original(1))
    print("Grouped changes across documents, late disk races and live input passed")
