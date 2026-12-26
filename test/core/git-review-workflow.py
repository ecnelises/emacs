# SPDX-License-Identifier: GPL-3.0-or-later
"""Never stage a different file or reset a different index entry from a stale review."""
import os
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory

from editor_pty import editor


def mx(cmd):
    return b"\x1bx" + cmd.encode() + b"\r"


with TemporaryDirectory(prefix="rev-git-review-") as tmp:
    home = Path(tmp).resolve()
    root = home / "work"
    root.mkdir()
    isolated = dict(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1", GIT_TERMINAL_PROMPT="0",
                    PATH="/usr/bin:/bin:/opt/homebrew/bin", LC_ALL="C")
    if not shutil.which("git", path=isolated["PATH"]):
        print("Git unavailable")
        raise SystemExit

    def git(*args):
        return subprocess.check_output(["git", *args], env=dict(HOME=str(home), **isolated), cwd=root)

    git("init", "-q", "-b", "main")
    git("config", "core.hooksPath", os.devnull)
    git("config", "user.name", "Tester")
    git("config", "user.email", "test@example.invalid")
    path = root / "real file.txt"
    path.write_text("base\n")
    git("add", "--", path.name)
    git("commit", "-qm", "base")

    def rewrite(value, stage=False):
        status = git("status", "--porcelain")
        before = path.stat()
        path.write_text(value + "\n")
        if stage:
            git("add", "--", path.name)
            assert index() == (value + "\n").encode()
        else:
            os.utime(path, ns=(before.st_atime_ns, before.st_mtime_ns))
        assert git("status", "--porcelain") == status

    def index():
        return git("show", ":" + path.name)

    with editor(path, "seen\n", **isolated) as (send, check):
        send(b"\x18g", b"Unstaged changes")
        rewrite("new!")
        send(b"s", b"File changed")
        assert index() == b"base\n"
        send(b"gs", b"Type yes")
        rewrite("late")
        send(b"yes\r", b"File changed")
        assert index() == b"base\n"
        send(b"gsyes\r", b"Staged file")
        assert index() == b"late\n"
        for key, value in ((b"u", "edit"), (b"c", "next")):
            rewrite(value, stage=True)
            send(key, b"Git state changed")
            assert index() == (value + "\n").encode()
            send(b"q", b"Cancelled")
            send(b"\x18g", b"Staged changes")
        send(b"gu", b"Type yes")
        rewrite("more", stage=True)
        send(b"yes\r", b"Git state changed")
        assert index() == b"more\n"
        send(b"guyes\r", b"Unstaged file")
        assert index() == b"base\n"
        send(b"q", b"Cancelled")
        send(b"\x03greal\r", b"Git actions")
        rewrite("last")
        send(b"stage file\r", b"File changed")
        assert index() == b"base\n"
        # A partially staged file can change only in the index, with
        # both the worktree and the two displayed "M" flags unchanged.
        git("add", "--", path.name)
        path.write_text("live\n")
        send(b"\x18g", b"Unstaged changes")
        path.write_text("side\n")
        git("add", "--", path.name)
        path.write_text("live\n")
        assert git("status", "--porcelain").startswith(b"MM ")
        send(b"s", b"Git state changed")
        assert index() == b"side\n" and path.read_text() == "live\n"
        send(b"q", b"Cancelled")
    print("Same-status worktree and index races, refresh, confirmation and partial staging passed")
