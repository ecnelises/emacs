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
    path = Path(tmp).resolve() / "restart with spaces.txt"
    with editor(path, "before\n", initial=path.name) as (send, check):
        send(b"!" + mx("restart-emacs"), b"Save or discard modified buffers")
        assert path.read_text() == "before\n"
        check(b"", "!before\n")
        send(mx("restart-emacs"), b"\x1b[?1049l")
        send(b"", b"C-x C-s save")
        check(b"\x1b<+", "+!before\n")


with TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    with editor(root / "health.cpp", "int x;\n", PATH="") as (send, check):
        send(mx("list-packages"), b"Bundled with Rev Emacs")
        send(b"h", b"Current buffer   cpp")
        send(b"", b"Missing clangd")
        send(b"", b"Missing ssh")
        send(b"l", b"Bundled with Rev Emacs")
        send(b"\r", b"Load bundled package  review")
        send(b"h", b"1 registered   1 loaded")
        send(b"q", b"Cancelled")
        check(b"!", "!int x;\n")
    (root / "health.cpp").unlink()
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
        menu = send(b"menl\t-19\r", b"Font: Menlo 19 pt")
        assert re.search(rb"\x1b\[7m> Menlo {125}\x1b\[0m", menu), menu[-500:]
        send(mx("set-frame-font") + b"Menlo-Regular\r", b"Font: Menlo-Regular 19 pt")

        opened = send(mx("dired-sidebar-toggle-sidebar"), b"2 entries   C-c ; j")
        assert b"src/" in opened and b"sibling.txt" in opened and b"redirect" not in opened
        expanded = send(b"\x03;jsrc/\r", b"4 entries   C-c ; j")
        assert "▾ src/".encode() in expanded and b"daily.scm" in expanded
        send(b"\x03;.", b".chez-project")
        send(b"\x03;jsrc/\r", "▸ src/".encode())
        send(b"\x03;jsibling\r", b"Opened sibling.txt")
        send(b"\x03;b", b"Sidebar closed")

    tree = root / "tree"
    nested = tree / "left" / "nested"
    right = tree / "right"
    nested.mkdir(parents=True)
    right.mkdir()
    (tree / ".chez-project").touch()
    (right / "same.txt").write_text("right file\n")
    for i in range(28):
        (tree / f"item-{i:02}.txt").touch()
    sidebar_status = b" entries   C-c ; j"
    with editor(nested / "same.txt", "left file\n", size=(12, 120)) as (send, check):
        shown = send(b"\x03;B", sidebar_status)
        assert b"Files tree" in shown and "▸ left/".encode() in shown
        shown = send(b"\x03;l", sidebar_status)
        assert "▾ nested/".encode() in shown and b"\x1b[7m      same.txt" in shown
        collapsed = send(b"\x1b[<0;3;3M\x1b[<0;3;3m", sidebar_status)
        assert "▸ left/".encode() in collapsed
        shown = send(b"\x1b[<0;3;3M\x1b[<0;3;3m", sidebar_status)
        assert "▾ nested/".encode() in shown

        send(b"\x03;jright/\r", sidebar_status)
        shown = send(b"\x03;j", b"1/34  Filter:")
        assert b"left/nested/same.txt" in shown and b"right/same.txt" in shown
        send(b"right/same.txt\r", b"Opened same.txt")
        check(b"\x1b<!", "!right file\n", right / "same.txt")
        send(b"\x03;jitem-16.txt\r", b"Opened item-16.txt")
        shown = send(b"\x03;l", sidebar_status)
        assert b"\x1b[7m  item-16.txt" in shown and b"\x1b[2;1H\x1b[2K  item-07.txt" in shown
        (tree / "aaa.txt").touch()
        send(b"\x03;r", sidebar_status)
        send(b"\x1b[<0;3;2M\x1b[<0;3;2m", b"Opened item-07.txt")

        # An expanded branch can disappear between scans. The remaining
        # listing must still refresh and must not follow a replacement link.
        nested.rename(root / "moved")
        nested.symlink_to(root / "moved")
        send(b"\x03;jleft/nested/same.txt\r", b"Directory changed. Refresh the tree")
        send(b"\x03;r", sidebar_status)
        shown = send(b"\x03;jsame.txt", b"1/1")
        assert b"right/same.txt" in shown and b"left/nested/same.txt" not in shown
        send(cancel, b"Cancelled")

    hidden = tree / ".meta"
    hidden.mkdir()
    with editor(hidden / "note.txt", "hidden file\n", size=(12, 120)) as (send, check):
        shown = send(b"\x03;l", sidebar_status)
        assert "▾ .meta/".encode() in shown and b"\x1b[7m    note.txt" in shown
        send(b"\x03;b", b"Sidebar closed")
        send(b"\x03;b", b"Files .meta   1 entries")
        send(b"\x18\x06" + str(tree / "item-20.txt").encode() + b"\r", b"Opened file")
        shown = send(b"\x03;l", sidebar_status)
        assert b"Files tree" in shown and b"\x1b[7m  item-20.txt" in shown

    # CSI-u and xterm modifyOtherKeys both encode Ctrl-Shift-Backspace.
    whole, other = b"\x1b[127;6u", b"\x1b[27;6;8~"
    top = b"\x1b<"
    lines = "one\r\n二😀\r\nthree\r\nlast"
    with editor(root / "lines.txt", lines) as (send, check):
        middle = top + b"\x0e\x06"
        check(middle + whole, "one\r\nthree\r\nlast")
        check(undo, lines)
        check(middle + whole + other + b"\x19", lines)
        check(middle + b"\x0b" + whole + b"\x19", lines)
        check(middle + b"\x1b2" + whole, "one\r\nlast")
        check(undo, lines)
        check(middle + b"\x1b0" + other, "one\r\n\r\nthree\r\nlast")
        check(undo, lines)
        check(middle + b"\x1b-" + whole, "one\r\nthree\r\nlast")
        check(undo, lines)
        check(b"\x1b>" + mx("kill-whole-line"), "one\r\n二😀\r\nthree\r\n")
        check(undo, lines)
        check(top + b"\x1b[8;6u", "二😀\r\nthree\r\nlast")

    tree = "* Parent\nchild\n** Nested\nbody\n* Next\n"
    with editor(root / "fold.org", tree) as (send, check):
        check(b"\t" + whole, "* Next\n")
        check(undo, tree)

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
        header = send(b"\x03cwpt", b"Editing capture")
        # After input replaces the echo area, the header still advertises
        # all actions. Deleting the entire draft must not strand its mode.
        assert b"C-c C-c finish  C-c C-k abort  C-c C-w refile" in header
        typing = send(b"x", b"\x1b[2;9H")
        assert b"\x1b[1;1H" not in typing
        send(whole + b"\x03\x0b", b"Capture aborted")
        check(b"\x03cwptfix\x03\x03", "* TODO fix\n")
        check(b"\x03owpnidea\x03\x03", "* TODO fix\n* Note idea\n")

    with editor(root / "quick.org", "* Work\n", size=(12, 46)) as (send, check):
        header = send(b"\x03o", b"New Org task")
        assert b"C-c C-k abort" in header and b"C-c C-w refile" in header
        hints = send(b"skip\x03", b"org-capture-refile")
        assert b"org-capture-finalize" in hints and b"org-capture-kill" in hints
        send(b"\x0b", b"Capture aborted")
        check(b"\x03oPlan\x03\x03", "* Work\n* TODO Plan\n")
        check(undo, "* Work\n")
        send(b"\x03\x18ttoday\x03\x0b", b"Capture aborted")
        check(b"\x03oQuick\r", "* Work\n* TODO Quick\n")
        send(b"\x03oMove\x03\x17", b"Refile under")
        send(cancel, b"Cancelled")
        check(b"\x03\x17Work\r", "* Work\n** TODO Move\n* TODO Quick\n")

    pairs = r'''
(import (cf extensions))
(set-default! 'org-capture-templates '(("Note" . "* Note %?")))
'''
    with editor(root / "pairs.org", "* TODO Keep\n", pairs) as (send, check):
        send(mx("org-capture"), b"Editing capture")
        # Moving point out of the draft must not toggle the existing task.
        check(b"write" + top + b"\x03\x03", "* TODO Keep\n* Note write\n")
        check(b"\x03oQuick\r", "* TODO Keep\n* Note write\n* Note Quick\n")

    capture, abort = b"\x03ct", b"\x03\x0b"
    with editor(root / "clean.org", "* Keep\n") as (send, check):
        send(capture + b"discard" + abort, b"Type yes")
        send(b"yes\r", b"Capture aborted")
        # Closing immediately must not prompt to save the restored file.
    with editor(root / "dirty.org", "* Keep\n") as (send, check):
        quit_editor = b"\x18\x03"
        send(b"\x05!" + capture + abort + quit_editor, b"Discard unsaved edits?")
        check(b"no\r", "* Keep!\n")
        check(capture, "* Keep!\n* TODO \n")
        send(abort + quit_editor, b"Discard unsaved edits?")
        check(b"no\r", "* Keep!\n")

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
