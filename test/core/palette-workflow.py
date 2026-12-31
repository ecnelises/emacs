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
               CHEZ_EDITOR_STATE="off")
    env.update(overrides)
    pending = b""

    def expect(keys, marker):
        nonlocal pending
        if keys:
            os.write(master, keys)
        deadline = time.monotonic() + (6 if keys else int(os.getenv("CHEZ_TEST_STARTUP_TIMEOUT", 6)))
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
    config = root / "revemacs"
    config.mkdir()
    theme = config / "theme.local"
    init = config / "init.scm"
    source = root / "syntax.py"
    source.write_text("def add(x): return x + 1\n")
    with session(root, source, COLORTERM="truecolor") as step:
        initial = step(b"", b"C-x C-s save")
        assert b"\x1b[38;2;111;85;163mdef" in initial and b"\x1b[48;2;247;247;247m" in initial
        screen = step(b"\x1bxload-theme\rsolarized-dark\r", b"Theme solarized-dark")
        assert b"\x1b[48;2;0;43;54m" in screen and b"\x1b[38;2;133;153;0mdef" in screen
        assert b"\x1b[38;2;131;148;150m" in screen
        screen = step(b"\x03;T", b"Theme solarized-light")
        assert b"\x1b[48;2;253;246;227m" in screen
        screen = step(b"\x1bxload-theme\rsystem\r", b"Theme system")
        assert b"\x1b[38;5;5mdef" in screen
        step(b"\x1bxset-font-weight\rsemibold\r", b"Font weight: semibold")
        font = b"\x1bxset-frame-font\r"
        step(font + b"IBM Plex Mono-18\r", b"Font: IBM Plex Mono 18 pt")
        step(font + b"Menlo-99\r", b"optional size from 9 to 42")
        step(font + b"\r", b"Font: IBM Plex Mono 18 pt")
        step(font + b"Menlo-Regular\r", b"Font: Menlo-Regular 18 pt")
        step(b"\x1bxtext-scale-increase\r", b"Font size 19")
        step(b"\x1bxtext-scale-reset\r", b"Font size 18")
    with session(root, source, CONFIG_THEME="solarized-dark") as step:
        screen = step(b"", b"C-x C-s save")
        assert b"\x1b[48;5;234m" in screen and b"\x1b[38;5;106mdef" in screen
        step(b"\x1bxsolarized-light\r", b"Theme solarized-light")
    state = root / "state"
    with session(root, source, CHEZ_EDITOR_STATE=str(state)) as step:
        step(b"", b"C-x C-s save")
        assert not (state / "theme.local").exists()
        step(b"\x1bxsolarized-dark\r", b"Theme solarized-dark")
        assert (state / "theme.local").read_text() == "solarized-dark\n"
    with session(root, source, CHEZ_EDITOR_STATE=str(state)) as step:
        assert b"\x1b[48;5;234m" in step(b"", b"C-x C-s save")
    with session(root, source, CHEZ_EDITOR_STATE=str(state), CONFIG_THEME="solarized-light") as step:
        assert b"\x1b[48;5;230m" in step(b"", b"C-x C-s save")
        assert (state / "theme.local").read_text() == "solarized-dark\n"
    # Auto persists the pair. Changing the host background resolves the
    # same preference to different palettes without touching theme.local.
    auto = root / "auto"
    with session(root, source, CHEZ_EDITOR_STATE=str(auto), COLORFGBG="15;0", COLORTERM="truecolor") as step:
        step(b"", b"C-x C-s save")
        screen = step(b"\x1bxauto-theme\r", b"Theme lacold-rainbow-auto")
        assert b"\x1b[48;2;30;31;32m" in screen
        step(b"\x1bxpreview-theme\rsolarized-light\r", b"Theme solarized-light (preview)")
        assert (auto / "theme.local").read_text() == "lacold-rainbow-auto\n"
    with session(root, source, CHEZ_EDITOR_STATE=str(auto), COLORFGBG="0;15", COLORTERM="truecolor") as step:
        assert b"\x1b[48;2;247;247;247m" in step(b"", b"C-x C-s save")
        assert (auto / "theme.local").read_text() == "lacold-rainbow-auto\n"
        step(b"\x03;T", b"Theme lacold-rainbow-dark")
        step(b"\x1bxload-theme\rsolarized-auto\r", b"Theme solarized-auto")
    with session(root, source, CHEZ_EDITOR_STATE=str(auto), COLORFGBG="15;default;0") as step:
        assert b"\x1b[48;5;234m" in step(b"", b"C-x C-s save")
        step(b"\x03;T", b"Theme solarized-light")
    # Theme definitions are part of the staged profile. Failed reloads
    # preserve the old colors and a preview never touches the state file.
    custom = (scheme / init.name).read_text() + """
(define-theme! 'test-light 'lacold-rainbow-light
  '((background . "#f0e1d2") (keyword . #x123456)))
(define-theme! 'test-dark 'lacold-rainbow-dark '((keyword . "#ddeeff")))
"""
    init.write_text(custom)
    with session(root, source, CHEZ_EDITOR_STATE=str(state), COLORTERM="truecolor") as step:
        step(b"", b"C-x C-s save")
        screen = step(b"\x1bxpreview-theme\rtest-light\r", b"Theme test-light (preview)")
        assert b"\x1b[38;2;18;52;86mdef" in screen and b"\x1b[48;2;240;225;210m" in screen
        assert (state / "theme.local").read_text() == "solarized-dark\n"
        step(b"\x03;T", b"Theme test-dark")
        assert (state / "theme.local").read_text() == "test-dark\n"
        init.write_text(custom.replace("#x123456", "#xfefefe") + "(define-theme! 'bad 'test-dark '((keyword . -1)))")
        step(b"\x03,R", b"Invalid RGB")
        screen = step(b"\x03;T", b"Theme test-light")
        assert b"\x1b[38;2;18;52;86mdef" in screen
        screen = step(b"\x1bxreset-theme\r", b"Theme lacold-rainbow-light")
        assert b"\x1b[38;2;111;85;163mdef" in screen and b"\x1b[48;2;247;247;247m" in screen
        assert (state / "theme.local").read_text() == "default\n"
        init.write_text(custom.replace("editor-theme! 'lacold-rainbow-light", "editor-theme! 'solarized-light"))
        screen = step(b"\x03,R", b"Reloaded Scheme profile")
        assert b"\x1b[48;2;253;246;227m" in screen
    # Legacy profiles may configure only editor-display!.
    init.write_text((scheme / init.name).read_text() + """
(editor-display! 'dark 'code #t "Menlo" 16 "PingFang SC")
""")
    with session(root, source) as step:
        step(b"", b"C-x C-s save")
        step(b"\x1bxpreview-theme\rsolarized-light\r", b"Theme solarized-light")
        step(b"\x1bxreset-theme\r", b"Theme lacold-blue-dark")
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
