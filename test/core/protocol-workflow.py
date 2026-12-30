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
        bufsize=0,
        env=env,
    )


_stdio_buf = b""


def read_json_line(proc, timeout=5.0):
    global _stdio_buf
    assert proc.stdout is not None
    fd = proc.stdout.fileno()
    deadline = time.monotonic() + timeout
    while b"\n" not in _stdio_buf:
        wait = max(0.0, deadline - time.monotonic())
        if wait == 0.0 or not select.select([fd], [], [], wait)[0]:
            return None
        chunk = os.read(fd, 65536)
        if not chunk:
            return None
        _stdio_buf += chunk
    line, _stdio_buf = _stdio_buf.split(b"\n", 1)
    return json.loads(line.decode("utf-8"))


def call(proc, req_id, method, params=None):
    payload = {"jsonrpc": "2.0", "id": req_id, "method": method}
    if params is not None:
        payload["params"] = params
    assert proc.stdin is not None
    proc.stdin.write((json.dumps(payload) + "\n").encode("utf-8"))
    proc.stdin.flush()
    while True:
        msg = read_json_line(proc, timeout=5.0)
        assert msg is not None, f"EOF/timeout waiting for response to {method}"
        if "id" in msg and msg["id"] == req_id:
            return msg


def check_symbols(proc, root):
    bench = os.environ.get("EMACS_TEST_SYMBOL_BENCH") == "1"
    for n in ((1000, 2000, 4000, 8000) if bench else (1024,)):
        path = root / f"items-{n}.scm"
        # Two symbols on a line, CRLF, multibyte scalars and ignored forms.
        text = "; 中文 😀\r\n#;(define ignored 0)\r\n(define a 0) (define b 1)\r\n"
        text += "".join(f"(define item-{i} {i})\r\n" for i in range(n))
        path.write_bytes(text.encode())
        params = {"path": str(path)}
        rev = call(proc, 100, "buffer/open", params)["result"]["revision"]
        lines = call(proc, 102, "buffer/read", dict(params, end_line=2))
        assert lines["result"]["text"] == "; 中文 😀\r\n#;(define ignored 0)\r\n"
        lines = call(proc, 103, "buffer/read", dict(params, start_line=n + 3, end_line=n + 3))
        assert lines["result"]["text"] == f"(define item-{n-1} {n-1})\r\n"
        elapsed = []
        for _ in range(5 if bench else 1):
            start = time.perf_counter_ns()
            result = call(proc, 101, "buffer/symbols", params)["result"]
            elapsed.append(time.perf_counter_ns() - start)
            assert result["revision"] == rev and result["backend"] == "Scheme"
            got = [(d["name"], d["line"]) for d in result["symbols"]]
            expected = [("a", 3), ("b", 3)] + [(f"item-{i}", 4 + i) for i in range(n)]
            assert got == expected, (len(got), got[:4], got[-4:])
        if bench:
            print(json.dumps({"symbols": n + 2, "rpc_ns": elapsed}), flush=True)


def check_proposal_batches(live, wait_for, keys, a, b):
    def read(path):
        return live("buffer/read", {"path": str(path)})["result"]

    def batch(path, author, start, end, text):
        base = read(path)
        return {"path": str(path), "base_text": base["text"],
                "expected_revision": base["revision"],
                "edits": [{"author": author, "start": start, "end": end, "text": text}]}

    one = batch(a, "Alpha", 0, 5, "ONE")
    one["edits"].append({"author": "Alpha", "start": 6, "end": 12, "text": "MID"})
    two = batch(a, "Beta", 0, 5, "TWO")
    other = batch(b, "Beta", 0, 3, "OTHER")
    review = live("proposal/open", {"files": [one]})["result"]["review_id"]
    wait_for(b"Review proposal   2/2 hunks")
    keys(b"n ", b"Hunk 2 rejected")

    def add(*files):
        return live("proposal/append", {"review_id": review, "files": files})

    assert "error" in add(other, batch(a, "Alpha", 0, 5, "CLASH"))
    assert "error" in add({**other, "path": str(a)})
    assert "error" in add(two, two)
    assert "error" in add({"path": str(a), "edits": two["edits"]})
    assert add(two)["result"]["review_id"] == review
    screen = wait_for(b"Merged proposal   0/3 hunks")
    assert b"Alpha" in screen and b"Beta" in screen and b"Conflict" in screen, screen
    assert b"1 pending" in screen, screen
    keys(b"n ", b"Hunk 2 accepted")
    keys(b"\x18ba.txt\r", b"HELLO")
    assert add(two, other)["result"]["review_id"] == review
    wait_for(b"Merged proposal   1/4 hunks")
    buffers = live("buffer/list", {})["result"]["buffers"]
    assert [buf["path"] for buf in buffers if buf["focused"]] == [str(a)], buffers
    keys(b"\x18b*Proposal*\r", b"1/4 hunks accepted")
    keys(b"\t", b"Pending choice at hunk 4")
    keys(b" ", b"Hunk 4 accepted")
    assert add(one, other)["result"]["review_id"] == review
    wait_for(b"Merged proposal   2/4 hunks")
    keys(b"\t", b"No pending choices")
    keys(b"\x03\x03", b"Applied 2/4 hunks in 2 files")
    assert read(a)["text"] == "TWO\nmiddle\nworld\n" and read(b)["text"] == "OTHER\nbar\n"
    assert "error" in add(two)
    keys(b"\x18u", b"HELLO")
    assert read(a)["text"] == one["base_text"] and read(b)["text"] == other["base_text"]


def check_proposal_refresh(live, wait_for, keys, a, b):
    def read(path):
        return live("buffer/read", {"path": str(path)})["result"]

    def spec(path, edits):
        doc = read(path)
        return {"path": str(path), "base_text": doc["text"],
                "expected_revision": doc["revision"], "edits": edits}

    def edit(start, end, text):
        result = live("buffer/edit", {"files": [
            {"path": str(a), "expected_revision": read(a)["revision"],
             "edits": [{"start": start, "end": end, "text": text}]}]})
        assert result["result"]["applied"] == 1, result

    first = spec(a, [{"author": "lint", "start": 0, "end": 5, "text": "AAA"},
                     {"author": "format", "start": 0, "end": 5, "text": "BBB"},
                     {"author": "lint", "start": 6, "end": 12, "text": "MID"},
                     {"author": "lint", "start": 13, "end": 18, "text": "END"}])
    second = spec(b, [{"author": "lint", "start": 0, "end": 3, "text": "TOP"}])
    assert live("proposal/open", {"files": [first, second]})["result"]["ok"]
    wait_for(b"Review proposal   3/5 hunks")
    keys(b"n ", b"Hunk 2 accepted")
    keys(b"n ", b"Hunk 3 rejected")

    # The writer moves every offset. Keep both the selected alternative
    # and the explicit rejection. A stale apply must not touch either file.
    edit(0, 0, "注😀\n")
    keys(b"\x03\x03", b"changed during review")
    assert read(a)["text"] == "注😀\n" + first["base_text"]
    assert read(b)["text"] == second["base_text"]
    keys(b"g", b"Refreshed proposal   3/5 hunks")
    keys(b" ", b"Hunk 3 accepted")
    keys(b" ", b"Hunk 3 rejected")

    # The writer now edits inside the previously independent final word.
    # Refresh again. Only the new conflict should lose its check mark.
    edit(18, 18, "!")
    keys(b"\x03\x03", b"changed during review")
    keys(b"g", b"Refreshed proposal   2/5 hunks")
    keys(b"\x03\x03", b"Applied 2/5 hunks in 2 files")
    assert read(a)["text"] == "注😀\nBBB\nmiddle\nwo!rld\n"
    assert read(b)["text"] == "TOP\nbar\n"
    assert a.read_text() == first["base_text"] and b.read_text() == second["base_text"]
    keys(b"\x18u", b"HELLO")
    assert read(a)["text"] == "注😀\nHELLO\nmiddle\nwo!rld\n"
    assert read(b)["text"] == second["base_text"]
    for _ in range(2):
        assert live("buffer/undo", {})["result"]["ok"]
    assert read(a)["text"] == first["base_text"]

    # A conflict choice is consent to replace the specific text on screen.
    # An external change to another open file must leave the old preview
    # intact. Once reconciled, even a same-length change needs a new choice.
    assert live("proposal/open", {"files": [first, second]})["result"]["ok"]
    wait_for(b"Review proposal   3/5 hunks")
    keys(b"n ", b"Hunk 2 accepted")
    b.write_text("external\n")
    keys(b"g", b"changed on disk")
    keys(b"\x03\x03", b"changed during review")
    assert read(b)["text"] == second["base_text"] and b.read_text() == "external\n"
    b.write_text(second["base_text"])
    keys(b"g", b"Refreshed proposal   4/5 hunks")
    edit(2, 3, "!")
    keys(b"g", b"Refreshed proposal   3/5 hunks")
    keys(b" ", b"Hunk 1 accepted")
    keys(b"n ", b"Hunk 2 accepted")
    keys(b"g", b"Refreshed proposal   4/5 hunks")
    keys(b"q", b"Proposal cancelled")
    assert read(a)["text"] == "HE!LO\nmiddle\nworld\n"
    assert live("buffer/undo", {})["result"]["ok"]
    assert read(a)["text"] == first["base_text"]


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
            if os.environ.get("EMACS_TEST_RPC_BENCH") == "1":
                timings = []
                for i in range(200):
                    start = time.perf_counter_ns()
                    reply = call(proc, 1000 + i, "protocol/hello")
                    timings.append(time.perf_counter_ns() - start)
                    assert reply["result"] == hello["result"]
                print(json.dumps({"hello_ns": timings}), flush=True)
            if os.environ.get("EMACS_TEST_SUBSCRIBER_BENCH") == "1":
                large = root / "subscribed.txt"
                large.write_text("一🙂line\n" * 100000)
                document = call(proc, 1200, "buffer/open", {"path": str(large)})["result"]
                assert call(proc, 1201, "session/subscribe")["result"]["subscribed"]
                event = read_json_line(proc)
                assert event["params"]["revision"] == document["revision"]
                timings = []
                for i in range(200):
                    start = time.perf_counter_ns()
                    reply = call(proc, 1202 + i, "protocol/hello")
                    timings.append(time.perf_counter_ns() - start)
                    assert reply["result"] == hello["result"]
                print(json.dumps({"subscriber_ns": timings}), flush=True)
                assert not call(proc, 1402, "session/subscribe", {"enabled": False})["result"]["subscribed"]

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
            check_symbols(proc, root)

            # Unknown method returns -32601.
            unknown = call(proc, 16, "no/such-method")
            assert unknown["error"]["code"] == -32601, unknown

            # Async push notification: subscribe, mutate via second client, receive session/changed.
            sub = call(proc, 17, "session/subscribe", {"enabled": True})
            assert sub["result"]["subscribed"] is True, sub
            cur_a = call(proc, 18, "buffer/open", {"path": str(a_path)})["result"]["revision"]
            edit_res = subprocess.run(
                [exe, "--rpc", f"--socket={sock}", "buffer/edit", json.dumps({
                    "files": [{
                        "path": str(a_path),
                        "expected_revision": cur_a,
                        "edits": [{"start": 0, "end": 5, "text": "PUSH!"}],
                    }],
                })],
                env=env, capture_output=True, text=True, timeout=5,
            )
            assert edit_res.returncode == 0, (edit_res.stdout, edit_res.stderr)
            pushed_rev = json.loads(edit_res.stdout)["result"]["files"][0]["revision"]
            got_push = None
            seen_msgs = []
            try:
                deadline = time.monotonic() + 5.0
                while time.monotonic() < deadline:
                    msg = read_json_line(proc, timeout=max(0.1, deadline - time.monotonic()))
                    if msg is None:
                        break
                    seen_msgs.append(msg)
                    if msg.get("method") == "session/changed" and "id" not in msg:
                        if msg["params"]["revision"] == pushed_rev:
                            got_push = msg
                            break
                assert got_push is not None, f"Did not receive async session/changed push notification (expected rev {pushed_rev}, seen={seen_msgs})"
            finally:
                # Revert edit so daemon is clean for shutdown.
                subprocess.run([exe, "--rpc", f"--socket={sock}", "buffer/undo"],
                               env=env, capture_output=True, text=True, timeout=5)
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

        # Closing stdin flushes all pending JSON replies, with no legacy
        # status line appended to the protocol stream at EOF.
        batch = "".join(json.dumps(dict(jsonrpc="2.0", id=i, method="protocol/hello")) + "\n"
                        for i in range(5))
        replies = subprocess.run([exe, "--rpc-stdio", f"--socket={sock}"], env=env,
                                 input=batch, capture_output=True, text=True, timeout=5, check=True)
        assert [json.loads(line)["id"] for line in replies.stdout.splitlines()] == list(range(5))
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

                def live(method, params):
                    res = subprocess.run(
                        [exe, "--rpc", f"--socket={sock2}", method, json.dumps(params)],
                        env=env2, capture_output=True, text=True, timeout=8)
                    return json.loads(res.stdout)

                # Two tools started before the user typed inside the first
                # range. Keep the independent final word at its new offset.
                target = {"path": str(a_path)}
                baseline = live("buffer/read", target)["result"]
                edits = [{"author": "lint", "start": 0, "end": 5, "text": "AAA"},
                         {"author": "format", "start": 0, "end": 5, "text": "BBB"},
                         {"author": "lint", "start": 13, "end": 18, "text": "END"}]
                spec = {**target, "base_text": baseline["text"],
                        "expected_revision": baseline["revision"], "edits": edits}
                bad = live("proposal/open", {"files": [{**spec, "base_text": "wrong"}]})
                assert "error" in bad, bad
                send_keys(b"\x1b<\x06\x06" + "人😀".encode(), "😀".encode())
                human = "HE人😀LLO\nmiddle\nworld\n"
                assert live("buffer/read", target)["result"]["text"] == human
                for order in (edits, edits[::-1]):
                    result = live("proposal/open", {"files": [{**spec, "edits": order}]})
                    assert result["result"]["ok"], result
                    screen = wait_for(b"Review proposal   1/3 hunks")
                    assert b"Conflict" in screen and b"lint" in screen and b"format" in screen, screen
                    send_keys(b" ", b"Hunk 1 accepted")
                    send_keys(b"n ", b"Hunk 2 accepted")
                    send_keys(b"a", b"Accepted independent hunks")
                    send_keys(b"\x03\x03", b"Applied 2/3 hunks")
                    assert live("buffer/read", target)["result"]["text"] == "BBB\nmiddle\nEND\n"
                    send_keys(b"\x18u", "😀".encode())
                    assert live("buffer/read", target)["result"]["text"] == human
                send_keys(b"\x18u", b"HELLO")
                assert live("buffer/read", target)["result"]["text"] == baseline["text"]
                check_proposal_refresh(live, wait_for, send_keys, a_path, b_path)
                check_proposal_batches(live, wait_for, send_keys, a_path, b_path)
                send_keys(b"\x18\x03", b"\x1b[?1049l")
                assert child.wait(timeout=3) == 0
            finally:
                if child.poll() is None:
                    child.kill()
    finally:
        os.close(master)
        os.close(slave)

print("Unified rev-emacs/1 JSON-RPC protocol workflow passed")
