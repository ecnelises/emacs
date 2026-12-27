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
        assert "styles" in hello["capabilities"] and "transport" in hello["capabilities"], hello

        # 2. Remote --transport pipe (SSH-compatible), 256-color syntax, C-s search, C-x 2 split.
        scm_path = root / "demo.scm"
        scm_path.write_text('(define (hello x)\n  "world")\n', encoding="utf-8")
        transport_cmd = f"{exe} --rpc-stdio --socket={sock}"
        master2, slave2 = pty.openpty()
        buf2 = b""

        def wait2(marker, timeout=8):
            global buf2
            end = time.monotonic() + timeout
            while marker not in buf2:
                if not select.select([master2], [], [], max(0, end - time.monotonic()))[0]:
                    raise AssertionError((marker, buf2[-1000:]))
                chunk = os.read(master2, 65536)
                assert chunk, buf2[-1000:]
                buf2 += chunk
            got, buf2 = buf2.split(marker, 1)
            return got

        def send2(data, marker, timeout=8):
            while data:
                data = data[os.write(master2, data):]
            return wait2(marker, timeout)

        try:
            fcntl.ioctl(master2, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 100, 0, 0))
            with subprocess.Popen([exe, "--attach", f"--transport={transport_cmd}"],
                                  stdin=slave2, stdout=slave2, stderr=slave2,
                                  cwd=root, env=env) as rclient:
                try:
                    wait2(b"[remote]")
                    # Open demo.scm and verify ANSI syntax colors are emitted.
                    send2(b"\x18\x06", b"Open file:")
                    screen = send2(f"{scm_path}\r".encode(), b"Opened ")
                    assert (b"\x1b[38;5;71m" in screen or b"\x1b[1;38;5;33m" in screen), screen[-1000:]

                    # C-s search jumps to line 2.
                    send2(b"\x13", b"Search:")
                    send2(b"world\r", b"Match at line 2")

                    # C-x 2 splits into two panes showing [remote]; C-x 1 collapses.
                    split_out = send2(b"\x182", b"Split window")
                    assert split_out.count(b"[remote]") >= 2, split_out[-1200:]
                    send2(b"\x181", b"Single window")

                    # M-x over RPC works; evaluation commands are blocked.
                    for command in ("eval-expression", "run-scheme-script", "racket-run",
                                    "racket-test", "ocaml-run", "scribble-build",
                                    "run-scheme", "scheme-send-region",
                                    "racket-send-definition", "ocaml-eval-phrase", "racket-enter"):
                        blocked = subprocess.run(
                            [exe, "--rpc", f"--socket={sock}", "command/run",
                             json.dumps({"name": command})],
                            env=env, capture_output=True, text=True, timeout=5,
                        )
                        assert blocked.returncode != 0 and "disabled over RPC" in blocked.stdout, blocked.stdout
                    listed = rpc(env, sock, "command/list", {"query": "end-of-buffer"})
                    assert any(c["name"] == "end-of-buffer" for c in listed["commands"]), listed
                    send2(b"\x1bx", b"M-x ")
                    send2(b"end-of-buffer\r", b"3:1")

                    # C-x n creates a new buffer, C-x k kills it cleanly.
                    send2(b"\x18n", b"New buffer")
                    send2(b"\x18k", b"Killed buffer")

                    # Detach cleanly; daemon stays alive.
                    send2(b"\x18\x03", b"\x1b[?1049l")
                    assert rclient.wait(timeout=5) == 0
                finally:
                    if rclient.poll() is None:
                        rclient.kill()
        finally:
            os.close(master2)
            os.close(slave2)

        # 3. 150 ms RTT predictive-echo latency test.
        proxy = root / "delay_proxy.py"
        proxy.write_text(f"""import subprocess, sys, threading, time
p = subprocess.Popen([{str(exe)!r}, "--rpc-stdio", "--socket={sock}"],
                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0)
def pump(src, dst, delay):
    while True:
        line = src.readline()
        if not line:
            break
        time.sleep(delay)
        dst.write(line)
        dst.flush()
    try:
        dst.close()
    except Exception:
        pass
t1 = threading.Thread(target=pump, args=(sys.stdin.buffer, p.stdin, 0.075), daemon=True)
t2 = threading.Thread(target=pump, args=(p.stdout, sys.stdout.buffer, 0.075), daemon=True)
t1.start(); t2.start()
t1.join(); t2.join()
sys.exit(p.wait())
""", encoding="utf-8")

        rpc(env, sock, "buffer/open", {"path": str(a_path)})
        rpc(env, sock, "buffer/seek", {"point": 0})
        master3, slave3 = pty.openpty()
        buf3 = b""

        def wait3(marker, timeout=8):
            global buf3
            end = time.monotonic() + timeout
            while marker not in buf3:
                if not select.select([master3], [], [], max(0, end - time.monotonic()))[0]:
                    raise AssertionError((marker, buf3[-1000:]))
                chunk = os.read(master3, 65536)
                assert chunk, buf3[-1000:]
                buf3 += chunk
            got, buf3 = buf3.split(marker, 1)
            return got

        try:
            fcntl.ioctl(master3, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 100, 0, 0))
            with subprocess.Popen([exe, "--attach", f"--transport=python3 {proxy}"],
                                  stdin=slave3, stdout=slave3, stderr=slave3,
                                  cwd=root, env=env) as dclient:
                try:
                    wait3(b"HI hello")
                    wait3(b"[remote]")
                    t0 = time.monotonic()
                    os.write(master3, b"Z")
                    wait3(b"ZHI hello")
                    echo_ms = (time.monotonic() - t0) * 1000.0
                    assert echo_ms < 100.0, f"Predictive echo took {echo_ms:.1f} ms (expected < 100 ms under 150 ms RTT)"
                    time.sleep(0.3)
                    os.write(master3, b"\x18\x03")
                    wait3(b"\x1b[?1049l")
                    assert dclient.wait(timeout=5) == 0
                finally:
                    if dclient.poll() is None:
                        dclient.kill()
        finally:
            os.close(master3)
            os.close(slave3)

        committed = rpc(env, sock, "buffer/read", {"path": str(a_path)})["text"]
        assert committed.startswith("ZHI hello"), committed
        rpc(env, sock, "buffer/undo")

        assert rpc(env, sock, "protocol/hello")["protocol"] == "rev-emacs/1"
    finally:
        # Re-save? No dirty edits left after undo reverted to saved state.
        subprocess.run([exe, "--rpc", f"--socket={sock}", "server/shutdown"],
                       env=env, capture_output=True, text=True, timeout=5)

print("revemacs --attach protocol-driven TTY thin client passed")
