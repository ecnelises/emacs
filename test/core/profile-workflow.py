# SPDX-License-Identifier: GPL-3.0-or-later
"""Drive a personal init.scm through the embedded editor, without a real clipboard."""
from contextlib import contextmanager
import fcntl
import json
import os
from pathlib import Path
import pty
import select
import shlex
import stat
import struct
import subprocess
import sys
from tempfile import TemporaryDirectory
import termios
import time

exe, scheme = (Path(p).resolve() for p in sys.argv[1:])
save, select_all = b"\x18\x13", b"\x18h"
script = b"#!/bin/sh\nexit 0\n"
insert_script = b"\x1b[200~" + script + b"\x1b[201~"


@contextmanager
def editor(*args, start=b"C-x C-s save", erase=None):
    master, slave = pty.openpty()
    pending = b""

    def send(keys, marker):
        nonlocal pending
        remaining = keys
        while remaining:
            remaining = remaining[os.write(master, remaining):]
        deadline = time.monotonic() + (8 if keys else int(os.getenv("CHEZ_TEST_STARTUP_TIMEOUT", 8)))
        while marker not in pending:
            if not select.select([master], [], [], max(0, deadline - time.monotonic()))[0]:
                raise AssertionError((args, keys, marker, pending[-700:]))
            data = os.read(master, 65536)
            assert data, pending[-700:]
            pending += data
        pending = pending.split(marker, 1)[1]

    try:
        fcntl.ioctl(master, termios.TIOCSWINSZ, struct.pack("HHHH", 18, 120, 0, 0))
        if erase is not None:
            attrs = termios.tcgetattr(slave)
            attrs[6][termios.VERASE] = erase
            termios.tcsetattr(slave, termios.TCSANOW, attrs)
        with subprocess.Popen([exe, "-nw", *args], env=env, cwd=root,
                              stdin=slave, stdout=slave, stderr=slave) as child:
            try:
                send(b"", start)
                yield send
                send(b"\x18\x03", b"\x1b[?1049l")
                assert child.wait(timeout=2) == 0, pending[-700:]
            finally:
                if child.poll() is None:
                    child.kill()
    finally:
        os.close(master)
        os.close(slave)


with TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    profile = root / "cfg" / "revemacs" / "init.scm"
    profile.parent.mkdir(parents=True)
    env = dict(HOME=str(root), XDG_CONFIG_HOME=str(profile.parent.parent),
               CHEZ_EDITOR_STATE=str(root / "state"), PATH="/usr/bin:/bin",
               TERM="xterm-256color", LC_ALL="en_US.UTF-8")

    clip = root / "clipboard"
    copy, paste = root / "mock copy", root / "mock paste"
    for tool, redirect in [(copy, ">"), (paste, "<")]:
        tool.write_text(f"#!/bin/sh\ncat {redirect} {shlex.quote(str(clip))}\n")
        tool.chmod(0o700)
    profile.write_text((scheme / "init.scm").read_text() + "\n"
                       "(editor-options! 'keep-selection 'start-workbench 'executable-scripts)\n"
                       f"(terminal-clipboard! {json.dumps(str(copy))} {json.dumps(str(paste))})\n")

    # Only literal local history rows are used. The files are never loaded as code.
    old = root / "old note.org"
    old.write_text("* Plan\n")
    proj = root / "old project"
    proj.mkdir()
    history = profile.parent / "recentf"
    projects = profile.parent / "projects.eld"
    history.write_text(";; header\n(setq recentf-list '(\"/ssh:host:/x\" \"~/old note.org\"))\n"
                       "(error \"should never execute\")\n")
    projects.write_text(';; data\n(("~/old project/"))\n')
    original = history.read_bytes(), projects.read_bytes()
    with editor(start=b"Workbench") as send:
        send(b"", b"old note.org")
        send(b"", b"~/old project")
        send(b"p", b"Find file: ~/")
        send(b"\x07b", b"Buffers")
        send(b"old note\r", b"* Plan")
        send(b"\x03W\x1bxdired-jump\r", b"Dired   ~")
        send(b"q", b"Previous buffer")
    assert original == (history.read_bytes(), projects.read_bytes())

    # The user's Workbench startup should allow activating a major mode
    # in the untitled document without first finding the scratch action.
    with editor(start=b"Workbench") as send:
        send(b"\x1bxorg-mode\r", b"Major mode: org")
        send(b"\x1bxcc-mode\rc++-mode\r", b"Major mode: cpp")
        send(b"\x18btest buffer\r", b"New buffer: test buffer")
        send(b"\x18b\r", b"1/3")

    # Startup without a file opens the dashboard. Cancel to edit an untitled script.
    new = root / "new.sh"
    with editor(start=b"Workbench") as send:
        send(b"\x07", b"Cancelled")
        send(insert_script + save, b"Save as new file")
        assert not new.exists()
        send(b"new.sh\r", b"Saved")
    assert new.read_bytes() == script
    assert stat.S_IMODE(new.stat().st_mode) == 0o700

    # A shebang never changes permissions on existing files.
    for mode in (0o640, 0o750):
        old = root / f"old-{mode:o}.sh"
        old.write_bytes(script)
        old.chmod(mode)
        with editor(old) as send:
            send(b"\x1b># edited" + save, b"Saved")
        assert old.read_bytes() == script + b"# edited"
        assert stat.S_IMODE(old.stat().st_mode) == mode

    # M-w keeps the selection in the personal profile, so typing replaces it.
    text = root / "words.txt"
    text.write_bytes(b"original")
    with editor(text) as send:
        send(select_all + b"\x1bw", b"Copied")
        send(b"replacement" + save, b"Saved")
        assert text.read_bytes() == b"replacement"

        # Copy retains the selection for cut. Paste must read the external value.
        send(select_all + b"\x03c", b"Copied")
        assert clip.read_bytes() == b"replacement"
        clip.unlink()
        send(b"\x03x", b"Cut")
        assert clip.read_bytes() == b"replacement"
        send(save, b"Saved")
        assert text.read_bytes() == b""
        clip.write_bytes("外部\npaste\n".encode())
        send(b"\x03v" + save, b"Saved")
        assert text.read_bytes() == clip.read_bytes()

        # The kill ring remains usable even when the external copy tool fails.
        copy.write_text("#!/bin/sh\nexit 3\n")
        send(select_all + b"\x03x", b"System copy failed. Text kept in kill ring")
        send(b"\x19" + save, b"Saved")
        assert text.read_bytes() == clip.read_bytes()

    # -Q bypasses the profile, including the executable bit and sticky selection.
    plain = root / "plain.sh"
    with editor("-Q", plain) as send:
        send(insert_script + select_all + b"\x1bw", b"Copied")
        send(b"# appended" + save, b"Saved")
    # mark-whole-buffer leaves point at the beginning. Copy deactivates the mark.
    assert plain.read_bytes() == b"# appended" + script
    assert not plain.stat().st_mode & 0o111

    # Respect stty erase on terminals that produce ^H for Backspace.
    for erase, help_key in [(b"\x08", b"\x1b[104;5u"), (b"\x7f", b"\x08")]:
        scratch = root / f"help-{erase.hex()}.txt"
        with editor(scratch, erase=erase) as send:
            send(b"ab" + erase + b"c" + save, b"Saved")
            assert scratch.read_text() == "ac"
            send(help_key + b"B", b"Bindings")
            send(b"\x07", b"Cancelled")

    # Load a machine-local file from the profile directory on each reload.
    # No dependencies on the user's actual agenda, account or clipboard.
    notes, tasks = root / "notes.org", root / "work.org"
    notes.write_text("* TODO 临时笔记\n")
    tasks.write_text("")
    custom = profile.with_name("custom.scm")
    custom.write_text(f'(set! notes {json.dumps(str(notes))})\n'
                      f'(set! tasks {json.dumps(str(tasks))})\n')
    profile.write_text((scheme / "init.scm").read_text().replace(
        "(profile-serve", """(define notes #f)
(define tasks #f)
(load (path-build (path-parent (car (command-line))) "custom.scm"))
(profile-serve""").replace(
        "(org-commands) (consult-commands) (workbench-commands)",
        """(org-commands "archive.org" tasks)
          (bind-command (consult-commands notes) "consult-buffer" "C-x b")
          (workbench-commands notes)"""))
    start = root / "start.scm"
    with editor(start) as send:
        send(b"\x03n", b"Notes")
        send(b"\x03ao", b"Open TODOs 1/1")
        send(b"\x07\x18b", b"Buffers")
        send(b"start.scm\r" + "测试".encode() + save, b"Saved")
        assert start.read_text() == "测试"
        send(b"\x03oPlan\r" + save, b"Saved")
        assert "* TODO Plan" in tasks.read_text()
        custom.write_text("(set! workbench-enabled? #f)\n")
        send(b"\x03,R", b"Reloaded Scheme profile")
        send(b"\x03n", b"Unbound key C-c n")
