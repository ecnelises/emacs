# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise live bindings and the shared Scheme UI with physical terminal keys."""
from pathlib import Path
import re
import shutil
import subprocess
from tempfile import TemporaryDirectory

from editor_pty import cancel, editor, undo


def mx(name):
    return b"\x1bx" + name.encode() + b"\r"


with TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    folder = root / "src"
    folder.mkdir()
    (root / ".chez-project").touch()
    (root / "sibling.txt").write_text("second")
    (root / "redirect").symlink_to(folder)
    source = folder / "daily.scm"
    forms = '(define (label) "new")\n(error \'test "must not run")\n('
    profile = r'''
(import (cf extensions))
(define (label) "old")
(define-interactive (show-label ctx) "Insert label" (insert! (label)))
(global-set-key! "C-c j" 'show-label)
'''
    with editor(source, forms, profile) as (send, check):
        check(b"\x03j", "old" + forms)
        check(undo, forms)
        send(b"\x1b<\x06\x1b\x18", b"Run trusted form at point")
        send(b"yes\r", b"Evaluated Scheme")
        check(b"\x1b<\x03j", "new" + forms)
        check(undo, forms)
        send(b'\x1b:(define (label) "bad") (error \'test "failed")\r', b"failed\x1b")
        check(b"\x1b<\x03j", "new" + forms)
        check(undo, forms)

        send(mx("ielm"), b"Live Scheme")
        send(b"(label)\n", b';; => "new"')
        send(b"(+ 40 2)\n", b";; => 42")
        send(b"\x18kyes\r", b"Buffer closed")
        send(b"\x03pf", b"sibling.txt")
        send(cancel, b"Cancelled")

        # The highlighted candidate fills all 132 cells up to the SGR reset.
        send(mx("set-frame-font"), b"Font family")
        menu = send(b"menl\t-19\r", b"Cocoa font: Menlo 19 pt")
        assert re.search(rb"\x1b\[7m> Menlo {125}\x1b\[0m", menu), menu[-500:]
        send(mx("set-frame-font") + b"Menlo-Regular\r", b"Cocoa font: Menlo-Regular 19 pt")

        opened = send(mx("dired-sidebar-toggle-sidebar"), b"Files " + root.name.encode())
        assert b"src/" in opened and b"sibling.txt" in opened and b"redirect" not in opened
        expanded = send(b"\x03;jsrc/\r", b"4 entries   C-c ; j")
        assert "▾ src/".encode() in expanded and b"daily.scm" in expanded
        send(b"\x03;.", b".chez-project")
        send(b"\x03;jsrc/\r", "▸ src/".encode())
        send(b"\x03;jsibling\r", b"Opened sibling.txt")
        send(b"\x03;b", b"Sidebar closed")

    templates = r'''
(import (cf extensions))
(set-default! 'org-capture-templates
  '(("wpt" "Task" entry current "* TODO %?")
    ("wpn" "Note" entry current "* Note %?")
    ("x" "Other" entry current "* Other %?")))
'''
    with editor(root / "notes.org", "", templates) as (send, check):
        send(b"\x03cwp", b"[t]Task")
        send(b"\x7f", b"[p]wp")
        send(cancel, b"Cancelled")
        check(b"\x03cwptfix\x03\x03", "* TODO fix\n")
        check(b"\x03owpnidea\x03\x03", "* TODO fix\n* Note idea\n")

    if shutil.which("git"):
        repo = root / "repo"
        repo.mkdir()
        path = repo / "two words.txt"

        def git(*args):
            return subprocess.check_output(["git", *args], cwd=repo)

        git("init", "-q", "-b", "main")
        path.write_text("base\n")
        git("add", "--", path.name)
        git("-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-qm", "base")
        with editor(path, "change\n", GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL="/dev/null") as (send, check):
            send(b"\x18g", b"Unstaged changes")
            send(b"d", b"Worktree diff")
            send(b"\r", b"Magit status")
            send(b"sno\r", b"Cancelled")
            assert not git("diff", "--cached")
            send(b"syes\r", b"Staged file")
            assert git("show", ":two words.txt") == b"change\n"
            send(b"uyes\r", b"Unstaged file")
            assert not git("diff", "--cached")
            (repo / "other").touch()
            send(b"s", b"Git state changed")
            send(b"g", b"Untracked files")
            send(b"q", b"Cancelled")
            send(mx("magit-diff-unstaged"), b"Worktree diff")
            send(b"q", b"Diff closed")
            send(mx("magit-dispatch") + b"status\r", b"*Magit*")
            send(b"q", b"Cancelled")
