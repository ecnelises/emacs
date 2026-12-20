# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise palette overrides, persistence and writing focus with real PTY keys."""
import contextlib
import fcntl
import os
from pathlib import Path
import pty
import select
import struct
import subprocess
import sys
import tempfile
import termios
import time

editor, scheme = map(Path, sys.argv[1:3])


@contextlib.contextmanager
def session(root, source, **overrides):
    master, slave = pty.openpty()
    env = dict(HOME=str(root), XDG_CONFIG_HOME=str(root), PATH="/usr/bin:/bin",
               CHEZ_EDITOR_STATE="off", **overrides)
    pending = b""

    def expect(keys, marker):
        nonlocal pending
        if keys:
            os.write(master, keys)
        deadline = time.monotonic() + 6
        while marker not in pending:
            if not select.select([master], [], [], max(0, deadline - time.monotonic()))[0]:
                raise AssertionError((marker, pending[-750:]))
            pending += os.read(master, 65536)
        seen, pending = pending.split(marker, 1)
        return seen

    try:
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 20, 100, 0, 0))
        with subprocess.Popen([editor.resolve(), "-nw", source], cwd=root, env=env,
                              stdin=slave, stdout=slave, stderr=slave) as child:
            try:
                yield expect
                expect(b"\x18\x03", b"\x1b[?1049l")
                assert child.wait(timeout=3) == 0
            finally:
                if child.poll() is None:
                    child.kill()
    finally:
        os.close(slave)
        os.close(master)


with tempfile.TemporaryDirectory(prefix="palette ") as tmp:
    root = Path(tmp).resolve()
    config = root / "emacs"
    config.mkdir()
    theme = config / "theme.local"
    init = config / "init.scm"
    source = root / "syntax.py"
    source.write_text("def add(x): return x + 1\n")
    profile = (scheme / init.name).read_text() + """
(import (cf palette))
(editor-theme! 'lacold-green-light (path-build (path-parent (car (command-line))) "theme.local"))
"""
    init.write_text(profile)
    toggle = b"\x03;T"
    with session(root, source) as step:
        initial = step(b"", b"C-x C-s save")
        assert b"\x1b[38;5;29mdef" in initial and not theme.exists()
        step(toggle, b"Theme lacold-green-dark")
        assert theme.read_text() == "lacold-green-dark\n"
        step(b"\x03;t", b"lacold-pink-dark")
        step(b"\x0e\x0e\x0e\x0e\r", b"Theme lacold-pink-dark")
        assert theme.read_text() == "lacold-pink-dark\n"
        init.write_text(profile + "(editor-theme! 'unknown)\n")
        step(b"\x03,R", b"Expected a theme name")
        step(toggle, b"Theme lacold-pink-light")
        init.write_text(profile)
    with session(root, source) as step:
        assert b"\x1b[38;5;125mdef" in step(b"", b"C-x C-s save")
        # An intervening external write invalidates the snapshot.
        theme.write_text("ia-dark\n")
        step(toggle, b"file changed on disk")
        assert theme.read_text() == "ia-dark\n"
        step(b"\x03,R", b"Reloaded Scheme profile")
        step(toggle, b"Theme lacold-blue-light")
    with session(root, source, CONFIG_THEME="solarized-light") as step:
        assert b"\x1b[38;5;100mdef" in step(b"", b"C-x C-s save")
        step(toggle, b"Theme solarized-dark")
        assert theme.read_text() == "lacold-blue-light\n"
    theme.write_text("not-a-color\n")
    with session(root, source) as step:
        step(b"", b"C-x C-s save")
        step(toggle, b"theme.local ignored")
        assert theme.read_text() == "not-a-color\n"
    theme.unlink()
    theme.symlink_to(source)
    with session(root, source) as step:
        step(b"", b"C-x C-s save")
        step(toggle, b"theme.local ignored")
        assert theme.is_symlink()
        assert source.read_text() == "def add(x): return x + 1\n"

    prose = root / "focus.txt"
    prose.write_text("第一句。第二句。\n")
    with session(root, prose) as step:
        step(b"", b"C-x C-s save")
        step(b"\x03;f", "第一句。\x1b[2m第二句。".encode())
        step(b"\x05", "\x1b[2m第一句。\x1b[0m第二句。".encode())
        step(b"\x03;f", b"Focus off")
    assert prose.read_text() == "第一句。第二句。\n"
