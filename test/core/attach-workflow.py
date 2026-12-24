# SPDX-License-Identifier: GPL-3.0-or-later
"""Protocol-driven TTY thin client (revemacs --attach) over rev-emacs/1."""
import fcntl
import json
import os
from pathlib import Path
import pty
import select
import struct
import subprocess
import sys
from tempfile import TemporaryDirectory
import termios
import time

exe = Path(sys.argv[1]).resolve()


def rpc(env, sock, method, params=None):
    cmd = [exe, "--rpc", f"--socket={sock}", method]
    if params is not None:
        cmd.append(json.dumps(params))
    res = subprocess.run(cmd, env=env, capture_output=True, text=True, timeout=5)
    assert res.returncode == 0, (method, res.stdout, res.stderr)
    return json.loads(res.stdout)["result"]


with TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    a_path = root / "a.txt"
    b_path = root / "b.txt"
    a_path.write_text("hello\nworld\n", encoding="utf-8")
    b_path.write_text("second\n", encoding="utf-8")

    sock = f"attach-{os.getpid()}"
    env = dict(
        os.environ,
        HOME=str(root),
        CHEZ_EDITOR_STATE="off",
        XDG_CONFIG_HOME=str(root),
        REV_EMACS_SOCKET_NAME=sock,
        TERM="xterm-256color",
        LC_ALL="en_US.UTF-8",
    )

    daemon = subprocess.run(
        [exe, "-nw", f"--daemon={sock}", "-Q", str(a_path)],
        env=env,
        capture_output=True,
        text=True,
        timeout=15,
    )
    assert daemon.returncode == 0, (daemon.stdout, daemon.stderr)

    try:
        master, slave = pty.openpty()
        buf = b""

        def wait_for(marker, timeout=8):
            global buf
            end = time.monotonic() + timeout
            while marker not in buf:
                if not select.select([master], [], [], max(0, end - time.monotonic()))[0]:
                    raise AssertionError((marker, buf[-800:]))
                chunk = os.read(master, 65536)
                assert chunk, buf[-800:]
                buf += chunk
            got, buf = buf.split(marker, 1)
            return got

        def send(data, marker, timeout=8):
            while data:
                data = data[os.write(master, data):]
            return wait_for(marker, timeout)

        try:
            fcntl.ioctl(master, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 100, 0, 0))
            with subprocess.Popen([exe, "--attach", f"--socket={sock}"],
                                  stdin=slave, stdout=slave, stderr=slave,
                                  cwd=root, env=env) as client:
                try:
                    wait_for(b"hello")
                    wait_for(b"[attached:")

                    # Type via thin client and save via protocol.
                    send(b"HI ", b"HI hello")
                    send(b"\x18\x13", b"Saved")
                    assert a_path.read_text(encoding="utf-8") == "HI hello\nworld\n"

                    # Mutate externally via --rpc; attached TTY must auto-refresh on idle.
                    rev = rpc(env, sock, "buffer/read", {"path": str(a_path)})["revision"]
                    rpc(env, sock, "buffer/edit", {
                        "files": [{
                            "path": str(a_path),
                            "expected_revision": rev,
                            "edits": [{"start": 0, "end": 3, "text": "OK "}],
                        }],
                    })
                    wait_for(b"OK hello")

                    # Undo via attached TTY must revert the external edit.
                    send(b"\x18u", b"HI hello")
                    txt = rpc(env, sock, "buffer/read", {"path": str(a_path)})["text"]
                    assert txt == "HI hello\nworld\n", txt

                    # Detach with C-x C-c; daemon must stay alive.
                    send(b"\x18\x03", b"\x1b[?1049l")
                    assert client.wait(timeout=5) == 0
                finally:
                    if client.poll() is None:
                        client.kill()
        finally:
            os.close(master)
            os.close(slave)

        # Daemon must still respond after client detached.
        hello = rpc(env, sock, "protocol/hello")
        assert "attach" in hello["capabilities"], hello
    finally:
        # Re-save? No dirty edits left after undo reverted to saved state.
        subprocess.run([exe, "--rpc", f"--socket={sock}", "server/shutdown"],
                       env=env, capture_output=True, text=True, timeout=5)

print("revemacs --attach protocol-driven TTY thin client passed")
