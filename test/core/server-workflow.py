# SPDX-License-Identifier: GPL-3.0-or-later
"""Isolated local clients, private sockets, and a real detachable PTY."""
import json
import os
import pty
import select
import socket
import stat
import subprocess
import termios
import time
from contextlib import contextmanager
from pathlib import Path
from tempfile import TemporaryDirectory
from editor_pty import exe, editor, save

client = exe.with_name("emacsclient")
finish = b"\x18#"
quit_editor = b"\x18\x03"


def mx(name):
    return b"\x1bx" + name.encode() + b"\r"


def multiplex(send, socket_path, probe):
    def request(n, method, **params):
        return json.dumps(dict(jsonrpc="2.0", id=n, method=method, params=params)).encode() + b"\n"

    # Queue both clients while the foreground editor owns the minibuffer.
    # Requests must not be mistaken for continuations of the typed key.
    probe.write_text("new document\n")
    send(b"\x18\x06", b"Find file")
    with socket.socket(socket.AF_UNIX) as first, socket.socket(socket.AF_UNIX) as second:
        for client in (first, second):
            client.settimeout(5)
            client.connect(str(socket_path))
        first.sendall(b"".join(request(i, "buffer/list") for i in range(12)))
        second.sendall(request(12, "buffer/open", path=str(probe), focus=False))
        assert not select.select([first, second], [], [], 0)[0]
        send(b"\x07", b"Cancelled")
        with first.makefile("rb") as a, second.makefile("rb") as b:
            reply = json.loads(b.readline())
            assert reply["id"] == 12 and reply["result"]["path"] == str(probe), reply
            replies = [json.loads(a.readline()) for _ in range(12)]
            assert [r["id"] for r in replies] == list(range(12))
            # A client with eleven buffered requests must yield to a peer.
            assert any(buf["path"] == str(probe) for buf in replies[1]["result"]["buffers"])
            # A single request spanning many native reads and an incomplete
            # request on a second connection both leave the first responsive.
            large = request(13, "protocol/hello", padding="x" * 70000)
            second.sendall(large[:-1])
            first.sendall(request(14, "protocol/hello"))
            assert json.loads(a.readline())["id"] == 14
            second.sendall(large[-1:])
            assert json.loads(b.readline())["id"] == 13

            # Leave a response larger than a Unix socket buffer unread.
            # A different client and the editor must be usable while the
            # reader is stalled. A queued event must not split a JSON line.
            document = probe.with_name("large.txt")
            contents = "一🙂line\n" * 100000
            document.write_text(contents)
            first.sendall(request(15, "buffer/open", path=str(document), focus=False))
            assert json.loads(a.readline())["result"]["size"] == len(contents)
            second.sendall(request(16, "session/subscribe"))
            assert json.loads(b.readline())["result"]["subscribed"]
            initial = json.loads(b.readline())["params"]
            # Disabling an already-disabled listener cannot remove a peer.
            first.sendall(request(21, "session/subscribe", enabled=False))
            assert not json.loads(a.readline())["result"]["subscribed"]
            second.sendall(request(17, "buffer/read", path=str(document))
                           + request(18, "protocol/hello"))
            assert select.select([second], [], [], 5)[0]
            started = time.perf_counter_ns()
            first.sendall(request(19, "protocol/hello"))
            assert json.loads(a.readline())["id"] == 19
            elapsed = time.perf_counter_ns() - started
            if os.environ.get("EMACS_TEST_RPC_BENCH") == "1":
                print(json.dumps({"reader_blocked_ns": elapsed}), flush=True)
            send(b"\x06\x18\x06", b"Find file")
            send(b"\x07", b"Cancelled")
            line = b.readline()
            assert line.endswith(b"\n"), len(line)
            response = json.loads(line)
            assert response["id"] == 17 and response["result"]["text"] == contents
            messages = [json.loads(b.readline()) for _ in range(2)]
            assert any(m.get("id") == 18 for m in messages)
            changed = next(m["params"] for m in messages if m.get("method") == "session/changed")
            assert changed["point"] == initial["point"] + 1
            assert changed["revision"] == initial["revision"]
            second.sendall(request(20, "session/subscribe", enabled=False))
            assert not json.loads(b.readline())["result"]["subscribed"]
            # An abandoned write is cleaned up independently.
            second.sendall(request(22, "buffer/read", path=str(document)))
            assert select.select([second], [], [], 5)[0]
            if os.environ.get("EMACS_TEST_LARGE_RPC") == "1":
                # With no reader the writer must eventually close, even
                # while an unrelated connection is active.
                end = time.monotonic() + 2.5
                while time.monotonic() < end:
                    first.sendall(request(23, "protocol/hello"))
                    assert json.loads(a.readline())["id"] == 23
                    time.sleep(0.1)
                incomplete = b.read()
                assert incomplete and not incomplete.endswith(b"\n")
                huge = probe.with_name("huge.txt")
                huge.write_text("🙂" * (4 * 1024 * 1024))
                first.settimeout(30)
                first.sendall(request(24, "buffer/open", path=str(huge), focus=False))
                assert json.loads(a.readline())["result"]["size"] == 4194304
                first.sendall(request(25, "buffer/read", path=str(huge)))
                error = json.loads(a.readline())
                assert error["id"] == 25 and "16 MiB" in error["error"]["message"]
                first.sendall(request(26, "buffer/read", path=str(huge), end=3))
                assert json.loads(a.readline())["result"]["text"] == "🙂🙂🙂"


def call(*args, ok=True):
    result = subprocess.run([client, "-s", name, *args], cwd=root, env=env, stdin=subprocess.DEVNULL, capture_output=True, timeout=6)
    assert (result.returncode == 0) == ok, (args, result)
    return result.stdout if ok else result.stderr


@contextmanager
def waiting(*args):
    with subprocess.Popen([client, "-s", name, *args], cwd=root, env=env) as child:
        try:
            yield child
            assert child.wait(timeout=5) == 0
        finally:
            if child.poll() is None:
                child.kill()


@contextmanager
def attached(*args):
    master, slave = pty.openpty()
    baseline = termios.tcgetattr(slave)
    pending = b""

    def send(keys, target):
        nonlocal pending
        if keys:
            os.write(master, keys)
        until = time.monotonic() + 6
        while target not in pending:
            if not select.select([master], [], [], max(0, until - time.monotonic()))[0]:
                raise AssertionError((target, pending[-500:]))
            pending += os.read(master, 65536)
        match, pending = pending.split(target, 1)
        return match

    try:
        with subprocess.Popen([client, "-s", name, "-t", *args], cwd=root, env=env,
                              stdin=slave, stdout=slave, stderr=slave) as child:
            try:
                send(b"", b"\x1b[?1049h")
                yield send
                send(b"", b"\x1b[?1049l")
                assert child.wait(timeout=2) == 0
                after = termios.tcgetattr(slave)
                # Darwin sets PENDIN when the driver returns to canonical
                # input. It clears on the next read, even after tcsetattr.
                after[3] &= ~getattr(termios, "PENDIN", 0)
                baseline[3] &= ~getattr(termios, "PENDIN", 0)
                assert after == baseline, (baseline, after)
            finally:
                if child.poll() is None:
                    child.kill()
    finally:
        os.close(master)
        os.close(slave)


with TemporaryDirectory() as tmp:
    root = Path(tmp)
    name = "rev-test-" + root.name
    env = dict(HOME=tmp, XDG_CONFIG_HOME=tmp, PATH="/usr/bin:/bin", LC_ALL="en_US.UTF-8",
               CHEZ_EDITOR_STATE="off", REV_EMACS_SOCKET_NAME=name)
    a = root / "one.txt"
    b = root / "文 & space.txt"
    c = root / "-three.txt"
    b.write_text("first\n中文tail\n")
    c.write_text("ok")
    with editor(a, "start", REV_EMACS_SOCKET_NAME=name) as (send, check):
        send(mx("server-start"), b"Server listening at")
        socket_path = Path(call("--ping").decode().split(" pid ")[0])
        assert socket_path.is_socket() and stat.S_IMODE(socket_path.stat().st_mode) == 0o600
        assert stat.S_IMODE(socket_path.parent.stat().st_mode) == 0o700
        assert b"Only a daemon" in call("--shutdown", ok=False)
        multiplex(send, socket_path, root.resolve() / "queue.txt")
        with socket.socket(socket.AF_UNIX) as blocked:
            blocked.connect(str(socket_path))
            blocked.sendall(b"-file /unfinished")
            call("-n", "-c", "+2:5", b)
            send(b"", b"Client file")
            check(b"!", "first\n中文!tail\n", b)
            blocked.sendall(b" -eval invalid\n")
            assert b"-error " in blocked.recv(1024)
        with waiting("+1:3", b, "+1:2", c) as first:
            send(b"", b"Client file")
            with waiting(b) as second:
                send(b"", b"Client file")
                send(b"!" + finish, b"Save changes")
                send(b"no\r", b"Client still waiting")
                assert second.poll() is None
                send(finish + b"yes\r", b"Next client file")
                assert first.poll() is None
            assert b.read_text() == "fi!rst\n中文!tail\n"
            check(b"B", "oBk", c)
            send(finish, b"Client finished")
        with waiting(c):
            send(b"", b"Client file")
            send(b"\x18k", b"Buffer closed")
        if "REV_TEST_GNU_CLIENT" in os.environ:
            subprocess.run([os.environ["REV_TEST_GNU_CLIENT"], "-s", socket_path, "-n", "+1:3", b.name],
                           timeout=5, cwd=root, env=env, check=True)
            send(b"", b"Client file")
            check(b"G", "fiG!rst\n中文!tail\n", b)
        send(mx("server-stop"), b"Server stopped")
        assert not socket_path.exists()
        call("--ping", ok=False)
    # A plain file must survive startup, even after an earlier server exited.
    socket_path.write_text("untouched")
    daemon = [exe, "-Q", "--daemon=" + name]
    try:
        result = subprocess.run(daemon, cwd=root, env=env, capture_output=True, timeout=8)
        assert result.returncode != 0 and socket_path.read_text() == "untouched", result
    finally:
        socket_path.unlink()
    with socket.socket(socket.AF_UNIX) as stale:
        stale.bind(str(socket_path))
    subprocess.run(daemon, cwd=root, env=env, check=True, timeout=8)
    try:
        assert b" pid " in call("--ping")
        other = subprocess.run(daemon, cwd=root, env=env, timeout=8, capture_output=True)
        assert other.returncode != 0 and b"in use" in other.stderr
        call("-n", "+1:2", a)
        with attached() as send:
            send(b"", b"Client file")
            send(b"X" + mx("server-status"), b"Server /tmp/rev-emacs-")
            assert b"Unsaved" in call("--shutdown", ok=False)
            assert b"requires a terminal" in call("-t", ok=False)
            send(quit_editor, b"\x1b[0m")
        assert a.read_text() == "start"
        with attached(a) as send:
            send(b"", b"sXtart")
            send(save, b"Saved")
            send(finish, b"\x1b[0m")
        assert a.read_text() == "sXtart"
    finally:
        if socket_path.exists():
            try:
                call("--shutdown")
            except (AssertionError, subprocess.TimeoutExpired):
                # The failing step can leave a changed but recoverable buffer.
                with attached(a) as send:
                    send(save, b"Saved")
                    send(finish, b"\x1b[0m")
                call("--shutdown")
    end = time.monotonic() + 3
    while socket_path.exists() and time.monotonic() < end:
        time.sleep(.02)
    assert not socket_path.exists()
    socket_path.with_name("." + name + ".lock").unlink(missing_ok=True)
print("Server, client waiting, frames, daemon, terminal detach and reconnect passed")
