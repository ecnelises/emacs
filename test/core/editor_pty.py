# SPDX-License-Identifier: GPL-3.0-or-later
"""One isolated editor and a deterministic, ordered stream of PTY events."""
from contextlib import contextmanager
import fcntl
import os
from pathlib import Path
import pty
import select
import struct
import subprocess
import sys
import termios
import time

exe = Path(sys.argv[2]).resolve()
scheme = Path(sys.argv[3]).resolve()
save, undo, redo, cancel = b"\x18\x13", b"\x18u", b"\x1b\x1f", b"\x07"


@contextmanager
def editor(path, content, extra="", *, initial=None, greeting=b"C-x C-s save", on_exit=b"",
           size=(20, 132), companions=(), on_spawn=None, **local):
    path.write_bytes(content.encode())
    home = path.parent
    env = dict(HOME=str(home), CHEZ_EDITOR_STATE="off", XDG_CONFIG_HOME=str(home),
               PATH="/usr/bin:/bin", TERM="xterm-256color", LC_ALL="en_US.UTF-8")
    env.update(local)
    if extra:
        profile = home / "test-init.scm"
        profile.write_text((scheme / "init.scm").read_text() + "\n" + extra + "\n")
        env["CHEZ_EDITOR_PROFILE"] = str(profile)
    master, slave = pty.openpty()
    pending = b""

    def send(keys, marker, seconds=5):
        nonlocal pending
        data = keys
        while data:
            data = data[os.write(master, data):]
        end = time.monotonic() + seconds
        alternatives = marker if isinstance(marker, tuple) else None
        while not (any(m in pending for m in alternatives) if alternatives else marker in pending):
            if not select.select([master], [], [], max(0, end - time.monotonic()))[0]:
                raise AssertionError((keys, marker, pending[-600:]))
            data = os.read(master, 65536)
            assert data, pending[-600:]
            pending += data
        if alternatives:
            marker = min((m for m in alternatives if m in pending), key=pending.index)
        read, pending = pending.split(marker, 1)
        return (read, marker) if alternatives else read

    def check(keys, expected, file=path):
        send(keys + save, b"Saved")
        assert file.read_bytes() == expected.encode(), (keys, file.read_bytes(), expected)

    try:
        fcntl.ioctl(master, termios.TIOCSWINSZ, struct.pack("HHHH", *size, 0, 0))
        started = time.perf_counter_ns()
        with subprocess.Popen([exe, "-nw", initial or path, *companions], stdin=slave, stdout=slave, stderr=slave,
                              cwd=home, env=env) as child:
            try:
                if on_spawn:
                    on_spawn(child.pid, started)
                send(b"", greeting, int(os.environ.get("CHEZ_TEST_STARTUP_TIMEOUT", 5)))
                yield send, check
                closing = send(b"\x18\x03", b"\x1b[?1049l")
                assert on_exit in closing
                assert child.wait(timeout=2) == 0
            finally:
                if child.poll() is None:
                    child.kill()
    finally:
        os.close(master)
        os.close(slave)
