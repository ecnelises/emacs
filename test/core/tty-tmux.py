# SPDX-License-Identifier: GPL-3.0-or-later
"""Run with the editor executable. Use a private tmux server and HOME."""
import os
from pathlib import Path
import shlex
import subprocess
import sys
from tempfile import TemporaryDirectory
import time


editor = Path(sys.argv[1]).resolve(strict=True)
with TemporaryDirectory(prefix="rev-tmux-") as tmp:
    root = Path(tmp)
    log = root / "terminal"
    env = dict(os.environ, HOME=tmp, XDG_CONFIG_HOME=tmp, CHEZ_EDITOR_STATE="off",
               REV_EMACS_KITTY_KEYBOARD="1", REV_EMACS_SYNC_OUTPUT="1", SHELL="/bin/sh")
    for name in ("TMUX", "TMUX_PANE", "CHEZ_EDITOR_PROFILE", "REV_EMACS_DAEMON"):
        env.pop(name, None)

    def tmux(*args, check=True):
        return subprocess.run(["tmux", "-f", "/dev/null", "-S", root / "server", *args],
                              cwd=root, env=env, check=check, capture_output=True, timeout=10)

    def wait(marker):
        end = time.monotonic() + 15
        while time.monotonic() < end:
            if log.exists() and marker in log.read_bytes():
                return
            time.sleep(.03)
        raise AssertionError((marker, log.read_bytes()[-500:] if log.exists() else b""))

    try:
        tmux("new-session", "-d", "-s", "editor", "-x", "100", "-y", "20",
             "while [ ! -f go ]; do sleep .03; done; exec " +
             shlex.join([str(editor), "-Q", "-nw", "test.txt"]))
        tmux("pipe-pane", "-t", "editor", "-O", "cat >" + shlex.quote(str(log)))
        (root / "go").touch()
        wait(b"C-x C-s save")
        tmux("send-keys", "test", "C-x", "C-s")
        wait(b"Saved")
        tmux("send-keys", "C-c", "t")
        wait(b"Terminal   C-] editor")
        tmux("send-keys", "exit", "Enter")
        wait(b"Shell exited")
        tmux("send-keys", "C-x", "C-c")
        wait(b"\x1b[?1049l")
        assert (root / "test.txt").read_bytes() == b"test"
        data = log.read_bytes()
        push, pop = b"\x1b[>1u", b"\x1b[<u"
        assert data.count(push) == data.count(pop) == 2
        assert data.index(push) < data.index(pop) < data.index(b"Terminal   C-] editor") < data.rindex(push)
        assert data.rindex(push) < data.rindex(pop) < data.index(b"\x1b[?1049l")
        start, end = b"\x1b[?2026h", b"\x1b[?2026l"
        frames = data.split(start)
        assert len(frames) > 2 and end not in frames[0]
        assert all(frame.count(end) == 1 for frame in frames[1:])
        print(f"tmux passed {len(frames)-1} synchronized frames, shell handoff and exit")
    finally:
        tmux("kill-server", check=False)
