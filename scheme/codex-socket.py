# SPDX-License-Identifier: GPL-3.0-or-later
"""Adapt the local Codex control socket to one JSON object per line.

Only a local, user-owned socket. Each Rev buffer owns its connection.
The daemon owns its lifetime. No subprocess management or remote access.
"""
import base64
import hashlib
import json
import os
from pathlib import Path
import socket
import stat
import struct
import sys
import threading

LIMIT = 4 * 1024 * 1024


def connect(path):
    path = Path(path).resolve(strict=True)
    directory = path.parent.stat()
    info = path.stat()
    if not (directory.st_uid == info.st_uid == os.getuid()
            and not directory.st_mode & 0o022 and stat.S_ISSOCK(info.st_mode)):
        raise ValueError("Untrusted control socket")
    sock = socket.socket(socket.AF_UNIX)
    sock.settimeout(2)
    sock.connect(str(path))
    stream = sock.makefile("rb")
    key = base64.b64encode(os.urandom(16))
    sock.sendall(b"GET / HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\n"
                 b"Connection: Upgrade\r\nSec-WebSocket-Version: 13\r\n"
                 b"Sec-WebSocket-Key: " + key + b"\r\n\r\n")
    if not stream.readline(1024).startswith(b"HTTP/1.1 101 "):
        raise ValueError("Upgrade failed")
    headers = {}
    for _ in range(48):
        line = stream.readline(2048)
        if line == b"\r\n":
            break
        name, value = line.split(b":", 1)
        headers[name.lower()] = value.strip()
    else:
        raise ValueError("Incomplete headers")
    accept = hashlib.sha1(key + b"258EAFA5-E914-47DA-95CA-C5AB0DC85B11").digest()
    if (headers.get(b"sec-websocket-accept") != base64.b64encode(accept)
            or headers.get(b"upgrade", b"").lower() != b"websocket"
            or b"upgrade" not in headers.get(b"connection", b"").lower().split(b", ")):
        raise ValueError("Invalid upgrade")
    sock.settimeout(None)
    return sock, stream


def bridge(sock, stream):
    lock = threading.Lock()

    def send(op, data):
        n = len(data)
        if n > LIMIT:
            raise ValueError("Message too large")
        size = (bytes([128 | n]) if n < 126 else
                struct.pack(">BH", 254, n) if n < 65536 else struct.pack(">BQ", 255, n))
        mask = os.urandom(4)
        frame = bytes([128 | op]) + size + mask + bytes(c ^ mask[i % 4] for i, c in enumerate(data))
        with lock:
            sock.sendall(frame)

    def write():
        try:
            while True:
                line = sys.stdin.buffer.readline(LIMIT + 1)
                if not line:
                    send(8, b'')
                    break
                if not line.endswith(b'\n'):
                    raise ValueError("Incomplete line")
                send(1, line[:-1])
        finally:
            sock.shutdown(socket.SHUT_RDWR)

    threading.Thread(target=write, daemon=True).start()
    message = None
    while True:
        head = stream.read(2)
        if not head:
            break
        first, size = head
        op, final = first & 15, first & 128
        if first & 112 or size & 128 or (op >= 8 and (not final or size > 125)):
            raise ValueError("Invalid frame")
        if size in (126, 127):
            size = struct.unpack(">H" if size == 126 else ">Q", stream.read(2 if size == 126 else 8))[0]
        if size > LIMIT or (op < 8 and message is not None and len(message) + size > LIMIT):
            raise ValueError("Response too large")
        data = stream.read(size)
        if len(data) != size:
            raise ValueError("Short frame")
        if op == 8:
            send(8, data)
            break
        if op == 9:
            send(10, data)
            continue
        if op == 10:
            continue
        if op == 1 and message is None:
            message = bytearray()
        elif op != 0 or message is None:
            raise ValueError("Expected text or continuation")
        message.extend(data)
        if final:
            # A pretty-printed message still occupies a single stdio line.
            obj = json.loads(message.decode("utf-8"))
            encoded = json.dumps(obj, ensure_ascii=False, separators=(",", ":")).encode()
            sys.stdout.buffer.write(encoded + b'\n')
            sys.stdout.buffer.flush()
            message = None


if __name__ == "__main__":
    try:
        sock, stream = connect(sys.argv[1])
        if sys.argv[2:] == ["--check"]:
            print("Codex shared server available")
        else:
            # Only this local preamble identifies a successful upgrade.
            print('{"method":"rev/connected"}', flush=True)
            bridge(sock, stream)
    except (OSError, ValueError, struct.error, RecursionError):
        sys.exit(1)
