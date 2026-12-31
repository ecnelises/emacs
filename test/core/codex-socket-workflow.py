# SPDX-License-Identifier: GPL-3.0-or-later
"""Shared WebSocket, stale socket fallback and private process ownership."""
import base64
import hashlib
import json
import os
from pathlib import Path
import socket
import struct
from tempfile import TemporaryDirectory
import threading
import sys

from editor_pty import editor

open_chat = b"\x1bxcodex\r"
ready = b"Ready   RET"
close_chat = b"\x18k"
source = "source\n"


def frame(op, data):
    n = len(data)
    return bytes([op]) + (bytes([n]) if n < 126 else struct.pack(">BH", 126, n)) + data


def receive(stream):
    first, size = stream.read(2)
    assert first == 129 and size & 128
    n = size & 127
    if n >= 126:
        n = struct.unpack(">H" if n == 126 else ">Q", stream.read(2 if n == 126 else 8))[0]
    key = stream.read(4)
    return json.loads(bytes(c ^ key[i % 4] for i, c in enumerate(stream.read(n))))


def serve(server, closed):
    with server.accept()[0] as client, client.makefile("rb") as stream:
        client.settimeout(5)
        assert stream.readline().startswith(b"GET / ")
        headers = dict(line.strip().split(b": ", 1) for line in iter(stream.readline, b"\r\n"))
        key = headers[b"Sec-WebSocket-Key"]
        accept = hashlib.sha1(key + b"258EAFA5-E914-47DA-95CA-C5AB0DC85B11").digest()
        client.sendall(b"HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\n"
                       b"Upgrade: websocket\r\nSec-WebSocket-Accept: " + base64.b64encode(accept) + b"\r\n\r\n")
        hello = receive(stream)
        assert hello["method"] == "initialize"
        client.sendall(frame(129, json.dumps(dict(id=hello["id"], result={})).encode()))
        assert receive(stream)["method"] == "initialized"
        start = receive(stream)
        assert start["method"] == "thread/start"
        result = dict(thread=dict(id="local"), model="模型", sandbox=dict(type="readOnly"), approvalPolicy="never")
        data = json.dumps(dict(id=start["id"], result=result), ensure_ascii=False).encode()
        split = data.index("模".encode()) + 1
        client.sendall(frame(1, data[:split]) + frame(137, b"ping") + frame(128, data[split:]))
        assert stream.read(2) == bytes([138, 132])
        mask = stream.read(4)
        assert bytes(a ^ b for a, b in zip(mask, stream.read(4))) == b"ping"
        assert not stream.read(1)
        closed.set()


with TemporaryDirectory(dir="/tmp") as tmp:
    root = Path(tmp)
    home = root / "config"
    sock = home / "app-server-control" / "app-server-control.sock"
    sock.parent.mkdir(parents=True, mode=0o700)
    doc = root / "example.txt"
    env = dict(CODEX_HOME=str(home))
    with socket.socket(socket.AF_UNIX) as server:
        server.bind(str(sock))
        server.listen()
        closed = threading.Event()
        threading.Thread(target=serve, args=(server, closed), daemon=True).start()
        with editor(doc, source, **env) as (send, check):
            data = send(open_chat, ready)
            assert "模型".encode() in data and b"shared" in data
            send(b"q", b"Returned to source")
            assert not closed.is_set()
            send(open_chat, ready)
            send(close_chat, b"Buffer closed")
            assert closed.wait(2)
    # The stale inode must not prevent a private session. Check that
    # killing the transcript releases just the process Rev launched.
    cli = root / "bin" / "codex"
    cli.parent.mkdir()
    cli.write_text("""#!/bin/sh
echo $$ > pid
exec python3 -I -u "%s" --peer
""" % Path(__file__).with_name("codex-workflow.py").resolve())
    cli.chmod(0o700)
    env['PATH'] = str(cli.parent) + ':' + str(Path(sys.executable).parent) + ':/usr/bin:/bin'
    with editor(doc, source, "(editor-codex-connection! 'shared)", **env) as (send, check):
        send(open_chat, b"Cannot connect to Codex shared socket")
        assert not (root / "pid").exists()
    with editor(doc, source, **env) as (send, check):
        assert b"private" in send(open_chat, ready)
        pid = int((root / "pid").read_text())
        send(b"q", b"Returned to source")
        os.kill(pid, 0)
        send(open_chat, ready)
        send(close_chat, b"Buffer closed")
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            pass
        else:
            raise AssertionError("Private app-server remained alive")
