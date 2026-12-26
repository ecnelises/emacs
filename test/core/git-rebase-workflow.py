# SPDX-License-Identifier: GPL-3.0-or-later
"""Edit a sequence file through the PTY, including a disposable Git rebase."""
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory

from editor_pty import editor, exe, scheme, undo, redo

down, move_up, move_down = b"\x0e", b"\x1bp", b"\x1bn"
checked_save, abort = b"\x03\x03", b"\x03\x0b"


def sequence(scenario, path):
    # Git passes this pathname as the last argument of GIT_SEQUENCE_EDITOR.
    home = Path(os.environ["HOME"]).resolve()
    assert home.name.startswith("rev-sequence-")
    assert path.resolve() == home / "work/.git/rebase-merge/git-rebase-todo"
    content = path.read_bytes().decode()
    # Recent Git versions insert the comment character before the subject.
    assert [line.split()[-1] for line in content.splitlines()[:3]] == ["A", "B", "C"]
    with editor(path, content) as (send, check):
        if scenario == "cancel":
            send(abort, b"Type yes")
            check(b"yes\r", "")
        else:
            assert scenario == "apply"
            send(down + down + move_up, b"Moved rebase instruction")
            send(b"f", b"Rebase   fixup")
            send(checked_save, b"Saved")
            kept = content.splitlines(keepends=True)
            kept[1], kept[2] = kept[2].replace("pick", "fixup", 1), kept[1]
            assert path.read_bytes() == "".join(kept).encode()
    (home / "sequence-result").write_text(scenario)


if sys.argv[4:5] == ["--sequence"]:
    sequence(sys.argv[5], Path(sys.argv[6]))
    raise SystemExit


with TemporaryDirectory(prefix="rev-sequence-") as tmp:
    home = Path(tmp).resolve()
    path = home / "git-rebase-todo"
    one, two = "  p abcd123  中文 😀", "pick\tabcde12 Subject pick"
    text = one + "\r\n" + two
    with editor(path, text) as (send, check):
        send(b"s", b"need a preceding commit")
        send(move_up, b"No adjacent instruction")
        check(down + b"f", text.replace("pick\t", "fixup\t"))
        check(undo, text)
        check(redo, text.replace("pick\t", "fixup\t"))
        send(move_up, b"need a preceding commit")
        check(b"r", text.replace("pick\t", "reword\t"))
        check(b"e", text.replace("pick\t", "edit\t"))
        check(b"d", text.replace("pick\t", "drop\t"))
        check(b"p" + move_up, two + "\r\n" + one)
        check(move_down, text)
        check(undo, two + "\r\n" + one)
        check(undo, text)
        send(abort, b"Type yes")
        send(b"no\r", b"Cancelled")
        send(abort + b"yes\r", b"Plan cleared")
        check(undo, text)

    text = "# Head\npick abcd123 First\nf -C abcd123 Second\nexec echo test\np malformed\n"
    with editor(path, text) as (send, check):
        send(b"p", b"Choose a commit instruction")
        check(down + down + b"f", text)
        check(b"s", text.replace("f -C", "squash"))
        send(move_down, b"Choose a commit instruction")
        send(checked_save, b"Check Git directive or object ID on line 4")
        send(down + down + b"p", b"Choose a commit instruction")
        check(undo, text)

    with editor(path, one) as (send, check):
        send(b"d" + checked_save, b"Type yes")
        send(b"no\r", b"Cancelled")
        assert path.read_text() == one
        check(undo, one)
        check(b"\x1b[200~f\x1b[201~", "f" + one)

    profile = "(import (cf extensions)) (mode-default! 'git-rebase 'bind-printable-keys #f)"
    with editor(path, one, profile) as (send, check):
        check(b"f", "f" + one)
    print("Actions, movement, validation, literal paste, mode override and undo passed")

    env = dict(HOME=str(home), GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1",
               GIT_TERMINAL_PROMPT="0", GIT_EDITOR="false", PATH="/usr/bin:/bin:/opt/homebrew/bin", LC_ALL="C")
    if not shutil.which("git", path=env["PATH"]):
        print("Git unavailable")
        raise SystemExit
    root = home / "work"
    root.mkdir()

    def git(*args):
        return subprocess.check_output(["git", *args], cwd=root, env=env)

    git("init", "-q", "-b", "main")
    git("config", "core.hooksPath", os.devnull)
    git("config", "user.name", "Tester")
    git("config", "user.email", "test@example.invalid")
    for name in ("base", "A", "B", "C"):
        (root / name).write_text(name + "\n")
        git("add", "--", name)
        git("commit", "-qm", name)
    start = git("rev-parse", "HEAD")
    tree = git("rev-parse", "HEAD^{tree}")
    for scenario in ("cancel", "apply"):
        env["GIT_SEQUENCE_EDITOR"] = shlex.join([sys.executable, str(Path(__file__).resolve()),
                                                 "--embedded", str(exe), str(scheme), "--sequence", scenario])
        result = subprocess.run(["git", "rebase", "-i", "HEAD~3"], cwd=root, env=env, capture_output=True)
        outcome = home / "sequence-result"
        assert outcome.is_file() and outcome.read_text() == scenario, result.stderr
        assert not (root / ".git/rebase-merge").exists() and not git("status", "--porcelain")
        assert tree == git("rev-parse", "HEAD^{tree}")
        if scenario == "cancel":
            assert result.returncode and start == git("rev-parse", "HEAD")
        else:
            assert result.returncode == 0, result.stderr
            assert git("log", "--format=%s") == b"B\nA\nbase\n"
            assert git("ls-tree", "--name-only", "HEAD~1") == b"A\nC\nbase\n"
    print("Git sequence editor cancellation, reorder and fixup in an isolated repository passed")
