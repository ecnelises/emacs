# SPDX-License-Identifier: GPL-3.0-or-later
"""Live indirect edits, undo, recovery ownership and Org subtrees."""
import os
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, redo, undo
from org_upstream import mx, upstream


clone, tree, other = b"\x184c", b"\x03\x18b", b"\x18o"
close, read_only, revert = b"\x18k", b"\x18\x11", b"\x18xg"
start, end = b"\x1b<", b"\x1b>"
with TemporaryDirectory() as tmp:
    root = Path(tmp)
    path = root / "note.txt"
    with editor(path, "a😀b\r\nc", CHEZ_EDITOR_STATE=str(root / "state")) as (send, check):
        for keys, size in ((b"\x18\x1b[43;6u", 18), (b"\x18\x1b[45;5u", 17),
                           (b"\x1b3\x18+", 20), (b"\x18\x1b[48;5u", 17)):
            send(keys, f"Font size {size}".encode())
        send(b"\x06" + clone, b"note.txt<2>")
        check(b"X" + other + b"Y", "aYX😀b\r\nc")
        check(other + undo, "aX😀b\r\nc")
        check(redo, "aYX😀b\r\nc")
        send(other + close, b"Close the indirect buffers first")
        send(read_only, b"Buffer is read-only")
        send(other + b"M", b"Buffer is read-only")
        send(other + read_only, b"Buffer is writable")
        send(other + b"Z" + close, b"Buffer closed")
        check(undo, "aYX😀b\r\nc")
        check(redo, "aYXZ😀b\r\nc")
        path.write_bytes(b"abc")
        send(revert, b"Reverted note.txt")
        check(b"", "abc")
        send(start + b"!" + revert, b"Discard unsaved edits")
        send(b"no\r", b"Cancelled")
        check(start + b"?", "?!abc")
    assert not list((root / "state").rglob("*.draft"))

    path = root / "outline.org"
    original = "#+TITLE: Test\n* P\n** Child\nbody\n* Tail\nend\n"
    expected = original.replace("body", "body!")
    if "ORG_SOURCE" in os.environ:
        assert upstream(root, original, r"""(switch-to-buffer (current-buffer))
          (goto-char 23)
          (let ((org-indirect-buffer-display 'other-window))
            (org-tree-to-indirect-buffer nil)
            (with-current-buffer org-last-indirect-buffer
              (princ (format "%d %d %d " (point-min) (point) (point-max)))
              (goto-char (point-max)) (insert "!"))
            (princ (buffer-string)))""") == "19 23 32 " + expected
    with editor(path, original) as (send, check):
        send(b"\x0e\x0e" + tree, b"outline.org::Child")
        check(other + end + b"!", expected)
        check(other + undo, original)
        check(redo, expected)
        # The previous live indirect view is reused for the same base.
        send(end + tree, b"outline.org::Tail")
        check(other + start + b"Z", expected.replace("* Tail", "Z* Tail"))
        send(close, b"Buffer closed")
        send(close, b"*scratch*")
    with editor(path, original.replace("\n", "\r\n"),
                "(import (cf extensions)) (set-default! 'org-indirect-buffer-display 'current-window)") as (send, check):
        send(b"\x0e\x0e\x1b1" + tree, b"outline.org::P")
        check(start + b"!", original.replace("* P", "!* P").replace("\n", "\r\n"))
        check(mx("switch-to-buffer-base") + start + b"?", "?"+original.replace("* P", "!* P").replace("\n", "\r\n"))
    with editor(path, "* TODO Task\nnote\n* Tail\n") as (send, check):
        send(b"\x03at", b"Open tasks")
        send(tree, b"outline.org::TODO Task")
        check(other + end + b"!", "* TODO Task\nnote!\n* Tail\n")
        check(start + b"\x03\x14", "* DONE Task\nnote!\n* Tail\n")
    custom = "#+TODO: WAIT | READY\n* P [0/1]\n** WAIT Child\nbody\n* Tail\n"
    with editor(path, custom) as (send, check):
        send(b"\x0e\x0e" + tree, b"outline.org::WAIT Child")
        check(other + b"\x03\x14", custom.replace("WAIT Child", "READY Child").replace("[0/1]", "[1/1]"))
        check(undo, custom)
        check(b"\x03\x18pK\rV\r", custom.replace("body", ":PROPERTIES:\n:K: V\n:END:\nbody"))
print("Indirect saves, restrictions, read-only guards, quick revert and Agenda passed")
