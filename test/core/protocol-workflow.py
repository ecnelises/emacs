# SPDX-License-Identifier: GPL-3.0-or-later
"""Unified versioned editor protocol (rev-emacs/1) over local Unix socket."""
import json
import os
from pathlib import Path
import fcntl
import pty
import select
import struct
import subprocess
import sys
from tempfile import TemporaryDirectory
import termios
import time

exe = Path(sys.argv[1]).resolve()


def rpc_stdio(env, socket_name):
    return subprocess.Popen(
        [exe, "--rpc-stdio", f"--socket={socket_name}"],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        env=env,
    )


def call(proc, req_id, method, params=None):
    payload = {"jsonrpc": "2.0", "id": req_id, "method": method}
    if params is not None:
        payload["params"] = params
    assert proc.stdin is not None and proc.stdout is not None
    proc.stdin.write(json.dumps(payload) + "\n")
    proc.stdin.flush()
    line = proc.stdout.readline()
    assert line, f"EOF waiting for response to {method}"
    return json.loads(line)


with TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    a_path = root / "a.txt"
    b_path = root / "b.txt"
    scm_path = root / "demo.scm"
    a_orig = "hello\nmiddle\nworld\n"
    b_orig = "foo\nbar\n"
    a_path.write_text(a_orig, encoding="utf-8")
    b_path.write_text(b_orig, encoding="utf-8")
    scm_path.write_text("(define (greet x) (string-append \"hi \" x))\n", encoding="utf-8")

    sock = f"proto-{os.getpid()}"
    env = dict(
        os.environ,
        HOME=str(root),
        CHEZ_EDITOR_STATE="off",
        XDG_CONFIG_HOME=str(root),
        REV_EMACS_SOCKET_NAME=sock,
    )

    daemon = subprocess.run(
        [exe, "-nw", f"--daemon={sock}", "-Q"],
        env=env,
        capture_output=True,
        text=True,
        timeout=15,
    )
    assert daemon.returncode == 0, (daemon.stdout, daemon.stderr)
    assert "Rev Emacs daemon" in daemon.stdout, daemon.stdout

    try:
        # 1. Persistent JSON-RPC stdio bridge.
        proc = rpc_stdio(env, sock)
        try:
            hello = call(proc, 1, "protocol/hello")
            assert hello["result"]["protocol"] == "rev-emacs/1", hello
            assert hello["result"]["version"] == 1, hello
            assert "edits" in hello["result"]["capabilities"], hello

            opened_a = call(proc, 2, "buffer/open", {"path": str(a_path)})
            assert "result" in opened_a, opened_a
            opened_b = call(proc, 3, "buffer/open", {"path": str(b_path)})
            assert "result" in opened_b, opened_b
            rev_a = opened_a["result"]["revision"]
            rev_b = opened_b["result"]["revision"]
            assert len(rev_a) == 64 and len(rev_b) == 64, (opened_a, opened_b)

            listed = call(proc, 4, "buffer/list")
            paths = {b["path"] for b in listed["result"]["buffers"]}
            assert str(a_path) in paths and str(b_path) in paths, listed

            read_full = call(proc, 5, "buffer/read", {"path": str(a_path)})
            assert read_full["result"]["text"] == a_orig, read_full
            read_slice = call(proc, 6, "buffer/read", {"path": str(a_path), "start_line": 2, "end_line": 2})
            assert read_slice["result"]["text"] == "middle\n", read_slice

            # Multi-file atomic edit (2 edits in a.txt, 1 in b.txt).
            edited = call(proc, 7, "buffer/edit", {
                "files": [
                    {
                        "path": str(a_path),
                        "expected_revision": rev_a,
                        "edits": [
                            {"start": 13, "end": 18, "text": "WORLD"},
                            {"start": 0, "end": 5, "text": "HELLO"},
                        ],
                    },
                    {
                        "path": str(b_path),
                        "expected_revision": rev_b,
                        "edits": [
                            {"start": 0, "end": 3, "text": "FOO"},
                        ],
                    },
                ],
            })
            assert edited["result"]["applied"] == 3, edited
            after_a = call(proc, 8, "buffer/read", {"path": str(a_path)})["result"]["text"]
            after_b = call(proc, 9, "buffer/read", {"path": str(b_path)})["result"]["text"]
            assert after_a == "HELLO\nmiddle\nWORLD\n", after_a
            assert after_b == "FOO\nbar\n", after_b

            # Stale revision must fail with JSON-RPC error and leave buffers unchanged.
            stale = call(proc, 10, "buffer/edit", {
                "files": [
                    {
                        "path": str(a_path),
                        "expected_revision": rev_a,
                        "edits": [{"start": 0, "end": 5, "text": "NOPE"}],
                    },
                ],
            })
            assert "error" in stale and "Revision mismatch" in stale["error"]["message"], stale
            assert call(proc, 11, "buffer/read", {"path": str(a_path)})["result"]["text"] == after_a

            # One workspace undo must revert BOTH files together.
            undone = call(proc, 12, "buffer/undo")
            assert undone["result"]["ok"] is True, undone
            assert call(proc, 13, "buffer/read", {"path": str(a_path)})["result"]["text"] == a_orig
            assert call(proc, 14, "buffer/read", {"path": str(b_path)})["result"]["text"] == b_orig

            # Symbol listing on Scheme buffer.
            syms = call(proc, 15, "buffer/symbols", {"path": str(scm_path)})
            names = [s["name"] for s in syms["result"]["symbols"]]
            assert "greet" in names, syms

            # Unknown method returns -32601.
            unknown = call(proc, 16, "no/such-method")
            assert unknown["error"]["code"] == -32601, unknown
        finally:
            if proc.stdin:
                proc.stdin.close()
            proc.wait(timeout=5)

        # 2. One-shot --rpc invocation.
        oneshot = subprocess.run(
            [exe, "--rpc", f"--socket={sock}", "protocol/hello"],
            env=env,
            capture_output=True,
            text=True,
            timeout=5,
        )
        assert oneshot.returncode == 0, (oneshot.stdout, oneshot.stderr)
        assert json.loads(oneshot.stdout)["result"]["protocol"] == "rev-emacs/1", oneshot.stdout
    finally:
        # Clean shutdown through unified protocol.
        stop = subprocess.run(
            [exe, "--rpc", f"--socket={sock}", "server/shutdown"],
            env=env,
            capture_output=True,
            text=True,
            timeout=5,
        )
        assert stop.returncode == 0, (stop.stdout, stop.stderr)
        # Wait briefly for socket cleanup.
        sock_path = Path(f"/tmp/rev-emacs-{os.getuid()}/{sock}")
        for _ in range(30):
            if not sock_path.exists():
                break
            time.sleep(0.05)

    # 3. Live proposal/open + interactive hunk review + buffer/save inside TTY editor.
    a_path.write_text(a_orig, encoding="utf-8")
    b_path.write_text(b_orig, encoding="utf-8")
    sock2 = f"proto-live-{os.getpid()}"
    env2 = dict(env, REV_EMACS_SOCKET_NAME=sock2, TERM="xterm-256color", LC_ALL="en_US.UTF-8")
    master, slave = pty.openpty()
    pending = b""

    def wait_for(marker, timeout=8):
        global pending
        end = time.monotonic() + timeout
        while marker not in pending:
            if not select.select([master], [], [], max(0, end - time.monotonic()))[0]:
                raise AssertionError((marker, pending[-800:]))
            chunk = os.read(master, 65536)
            assert chunk, pending[-800:]
            pending += chunk
        got, pending = pending.split(marker, 1)
        return got

    def send_keys(data, marker, timeout=8):
        while data:
            data = data[os.write(master, data):]
        return wait_for(marker, timeout)

    try:
        fcntl.ioctl(master, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 120, 0, 0))
        with subprocess.Popen([exe, "-nw", f"--server={sock2}", "-Q", str(a_path)],
                              stdin=slave, stdout=slave, stderr=slave,
                              cwd=root, env=env2) as child:
            try:
                wait_for(b"Server listening")
                live_sock = Path(f"/tmp/rev-emacs-{os.getuid()}/{sock2}")
                for _ in range(30):
                    if live_sock.exists():
                        break
                    time.sleep(0.05)
                assert live_sock.exists(), "Live server socket did not appear"

                proposal_params = json.dumps({
                    "title": "Live RPC proposal",
                    "files": [
                        {
                            "path": str(a_path),
                            "expected_revision": None,
                            "edits": [
                                {"start": 0, "end": 5, "text": "HELLO"},
                                {"start": 13, "end": 18, "text": "WORLD"},
                            ],
                        },
                        {
                            "path": str(b_path),
                            "expected_revision": None,
                            "edits": [
                                {"start": 0, "end": 3, "text": "FOO"},
                            ],
                        },
                    ],
                })
                pop = subprocess.run(
                    [exe, "--rpc", f"--socket={sock2}", "proposal/open", proposal_params],
                    env=env2,
                    capture_output=True,
                    text=True,
                    timeout=5,
                )
                assert pop.returncode == 0, (pop.stdout, pop.stderr)
                screen = wait_for(b"Review proposal   3/3 hunks")
                assert b"Live RPC proposal" in screen, screen[-800:]

                # Reject Hunk 2 and apply Hunks 1 & 3.
                send_keys(b"n", b"Proposed change")
                send_keys(b" ", b"Hunk 2 rejected")
                send_keys(b"\x03\x03", b"Applied 2/3 hunks in 2 files")

                # Verify buffers over RPC, then save all over RPC and check disk.
                ra = subprocess.run(
                    [exe, "--rpc", f"--socket={sock2}", "buffer/read", json.dumps({"path": str(a_path)})],
                    env=env2, capture_output=True, text=True, timeout=5,
                )
                rb = subprocess.run(
                    [exe, "--rpc", f"--socket={sock2}", "buffer/read", json.dumps({"path": str(b_path)})],
                    env=env2, capture_output=True, text=True, timeout=5,
                )
                assert json.loads(ra.stdout)["result"]["text"] == "HELLO\nmiddle\nworld\n", ra.stdout
                assert json.loads(rb.stdout)["result"]["text"] == "FOO\nbar\n", rb.stdout

                saved = subprocess.run(
                    [exe, "--rpc", f"--socket={sock2}", "buffer/save"],
                    env=env2, capture_output=True, text=True, timeout=5,
                )
                assert saved.returncode == 0, (saved.stdout, saved.stderr)
                assert a_path.read_text(encoding="utf-8") == "HELLO\nmiddle\nworld\n"
                assert b_path.read_text(encoding="utf-8") == "FOO\nbar\n"

                send_keys(b"\x18\x03", b"\x1b[?1049l")
                assert child.wait(timeout=3) == 0
            finally:
                if child.poll() is None:
                    child.kill()
    finally:
        os.close(master)
        os.close(slave)

print("Unified rev-emacs/1 JSON-RPC protocol workflow passed")
