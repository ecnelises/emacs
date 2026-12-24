# SPDX-License-Identifier: GPL-3.0-or-later
"""Drive file and Git actions in an isolated project through real PTY input."""
import contextlib
import fcntl
import os
from pathlib import Path
import pty
import select
import shutil
import struct
import subprocess
import sys
import tempfile
import termios
import time


command = ([Path(sys.argv[2]).resolve(), "-nw"] if sys.argv[1] == "--embedded"
           else sys.argv[1:])
act = b"\x03;e"
mx = b"\x1bx"
quit_keys = b"\x18\x03"


@contextlib.contextmanager
def editor(*files):
    master, slave = pty.openpty()
    pending = b""

    def send(keys, marker):
        nonlocal pending
        while keys:
            keys = keys[os.write(master, keys):]
        deadline = time.monotonic() + 5
        while marker not in pending:
            if not select.select([master], [], [], max(0, deadline - time.monotonic()))[0]:
                raise AssertionError((marker, pending[-650:]))
            pending += os.read(master, 65536)
        pending = pending.split(marker, 1)[1]

    try:
        fcntl.ioctl(master, termios.TIOCSWINSZ, struct.pack("HHHH", 15, 130, 0, 0))
        with subprocess.Popen([*command, *files], env=env, stdin=slave,
                              stdout=slave, stderr=slave) as child:
            try:
                send(b"", b"C-x C-s save")
                yield send
                send(quit_keys, b"\x1b[?1049l")
                assert child.wait(timeout=3) == 0
            finally:
                if child.poll() is None:
                    child.kill()
    finally:
        os.close(slave)
        os.close(master)


with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    env = {k: v for k, v in os.environ.items() if not k.startswith(("GIT_", "CHEZ_EDITOR_"))}
    env.update(HOME=str(root), XDG_CONFIG_HOME=str(root / "config"),
               CHEZ_EDITOR_STATE=str(root / "state"),
               GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1")
    repo = root / "local ' $ 中文"
    repo.mkdir()
    current = repo / "work.txt"
    current.write_text("hello\n")
    other = repo / "source.bin"
    other.write_bytes(b"\x00\xff\x81")
    link = repo / "link"
    link.symlink_to(current)
    with editor(link) as send:
        send(mx + b"rename-file\rwork.txt\r", b"already open")
        send(b"x" + mx + b"copy-file\rwork.txt\r", b"Save changes")
        send(b"\x1f" + mx + b"rename-file\rwork.txt\r", b"already open")
        assert current.read_text() == "hello\n" and link.is_symlink()
    with editor(current, repo / "open.txt") as send:
        send(b"\x1b[59;5uw/context actions", b"0/0")
        send(b"\x07", b"Cancelled")
        send(mx + b"duplicate\r", b"Read-only")
        send(b"q" + mx + b"workbench-search\rcontext actions\r", b"Actions ")
        send(b"\x07", b"Cancelled")
        send(b"\x1b[59;5ue", b"Line  Duplicate")
        send(b"\x07", b"Cancelled")
        send(b"\x03,l" + act + b"upper\r\x18\x13", b"Saved")
        assert current.read_text() == "HELLO\n"
        send(act + b"make dir\rnotes\ryes\r", b"Created directory")
        send(mx + b"copy-file\r\rnotes/new.txt\ryes\r", b"Copied to")
        assert (repo / "notes/new.txt").read_bytes() == current.read_bytes()
        send(act + b"copy file\rsource.bin\rprivate.bin\ryes\r", b"Copied to")
        assert (repo / "private.bin").read_bytes() == other.read_bytes()
        send(mx + b"rename-file\rprivate.bin\rmoved.bin\ryes\r", b"Renamed to")
        assert (repo / "moved.bin").read_bytes() == other.read_bytes()
        assert not (repo / "private.bin").exists()
        send(mx + b"rename-file\rwork.txt\r", b"already open")
        send(mx + b"copy-file\r\ropen.txt\r", b"already open")
        send(mx + b"copy-file\r\rlink\r", b"already exists")
        send(mx + b"copy-file\rlink\r", b"regular file")
        with editor(repo / "reserved.txt"):
            send(mx + b"copy-file\r\rreserved.txt\r", b"Already open in a Chez workspace")
            assert not (repo / "reserved.txt").exists()
        send(mx + b"rename-file\rsource.bin\rcancel.bin\rno\r", b"Cancelled")
        send(mx + b"rename-file\rsource.bin\rrace.bin\r", b"Type yes")
        (repo / "race.bin").write_bytes(b"unchanged")
        send(b"yes\r", b"already exists")
        send(mx + b"copy-file\rsource.bin\rcancel.bin\r", b"Type yes")
        other.write_bytes(b"new version")
        send(b"yes\r", b"Source file changed")
        assert not (repo / "cancel.bin").exists()
        assert (repo / "race.bin").read_bytes() == b"unchanged"
        assert current.read_bytes() == b"HELLO\n" and link.is_symlink()
        # The mark is authoritative even after point advances to another row.
        send(b"\x18\x0a/moved.bin\rmCmarked.bin\ryes\r", b"Copied to")
        assert (repo / "marked.bin").read_bytes() == b"\x00\xff\x81"
        send(b"/marked.bin\rRrenamed.bin\ryes\r", b"Renamed to")
        assert (repo / "renamed.bin").read_bytes() == b"\x00\xff\x81"
        assert not (repo / "marked.bin").exists()
        send(b"/moved.bin\rm/renamed.bin\rmC", b"Copy 2 files to directory")
        send(b"\x07", b"Cancelled")
        send(b"U+new folder\ryes\r", b"Created directory")
        assert (repo / "new folder").is_dir()
        send(b"q", b"Previous buffer")
    print("Selection menu, copy, rename, directory and conflict protection passed")

    if shutil.which("git"):
        def git(*args):
            return subprocess.check_output(["git", *args], cwd=repo, env=env)

        git("init", "-q")
        git("config", "user.name", "Fixture")
        git("config", "user.email", "editor@example.invalid")
        git("config", "core.hooksPath", os.devnull)
        strange = repo / "-[$]* ' 中.txt"
        strange.write_text("first\n")
        with editor(current) as send:
            send(act + b"git stage\r-[$]\ryes\r", b"Staged file")
            assert git("diff", "--cached", "--name-only", "-z") == os.fsencode(strange.name) + b"\0"
            send(mx + b"git-unstage\r\ryes\r", b"Unstaged file")
            assert not git("diff", "--cached", "--name-only")
            send(mx + b"git-stage\rwork.txt\rno\r", b"Cancelled")
            assert not git("diff", "--cached", "--name-only")
            send(b"x" + mx + b"git-stage\rwork.txt\r", b"Save changes")
            send(b"\x1f" + mx + b"git-stage\r-[$]\r", b"Type yes")
            strange.write_text("race\n")
            send(b"yes\r", b"File changed")
            send(b"\x03g-[$]\rstage\ryes\r", b"Staged file")
            send(act + b"git commit\r-[$]\r", b"+race")
            send(b"\r\rFirst\r", b"Type yes")
            strange.write_text("new index\n")
            git("add", "--", strange.name)
            send(b"yes\r", b"Git state changed")
            assert not git("log", "--all", "--oneline")
            strange.write_text("unstaged\n")
            send(b"\x03g-[$]\rcommit\r\rLiteral $(touch ignored)\ryes\r", b"Committed staged changes")
            assert git("log", "-1", "--format=%s") == b"Literal $(touch ignored)\n"
            assert not (repo / "ignored").exists()
            assert git("show", "HEAD:" + strange.name) == b"new index\n"
            assert strange.read_bytes() == b"unstaged\n"
            send(mx + b"git-commit\r", b"Nothing staged")
            strange.unlink()
            send(mx + b"git-stage\r-[$]\ryes\r", b"Staged file")
            assert git("diff", "--cached", "--name-only", "-z") == os.fsencode(strange.name) + b"\0"
            send(b"\x03g-[$]\runstage\ryes\r", b"Unstaged file")
            assert not strange.exists()
            strange.write_bytes(b"new index\n")
            git("mv", "--", strange.name, "new path.txt")
            send(b"\x03grenamed\runstage\ryes\r", b"Unstaged file")
            assert not git("diff", "--cached", "--name-only")
            assert not strange.exists() and (repo / "new path.txt").read_bytes() == b"new index\n"
            # Literal pathspecs still recurse when a directory becomes
            # a single file. Never modify its children by implication.
            collision = repo / "collision"
            collision.mkdir()
            (collision / "child").write_text("original\n")
            git("add", "--", collision.name)
            git("commit", "-qm", "Add child")
            (collision / "child").unlink()
            collision.rmdir()
            collision.write_text("replacement\n")
            send(mx + b"git-stage\runtracked collision\r", b"changes overlap")
            assert not git("diff", "--cached", "--name-only")
            git("add", "--", collision.name)
            before = git("diff", "--cached", "--raw")
            send(mx + b"git-unstage\radded collision\r", b"changes overlap")
            assert git("diff", "--cached", "--raw") == before
        print("Git literal stage, unstage, index review, stale checks and staged-only commit passed")
