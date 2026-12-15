# SPDX-License-Identifier: GPL-3.0-or-later
"""Normalize and trim the virtual cursor's line over peer protocol v1."""
import json
import sys
import unicodedata


class Peer:
    def __init__(self):
        self.sequence = 0
        self.revision = 1  # hello carries the protocol version
        self.request("hello")

    def request(self, operation, *args):
        frame = [self.sequence, operation, self.revision, *args]
        data = json.dumps(frame, ensure_ascii=False, separators=(",", ":")).encode()
        if len(data) >= 65536:
            raise ValueError("request too large")
        sys.stdout.buffer.write(data + b"\n")
        sys.stdout.buffer.flush()
        reply = sys.stdin.buffer.readline(65537)
        if len(reply) > 65536 or not reply.endswith(b"\n"):
            raise ValueError("incomplete reply")
        number, self.revision, self.cursor, self.size, value = json.loads(reply)
        if number != self.sequence:
            raise ValueError("out-of-order reply")
        self.sequence += 1
        return value


def main():
    peer = Peer()
    start, end = peer.request("line")
    text = "".join(peer.request("read", i, min(end, i + 8192))
                   for i in range(start, end, 8192))
    body = text[:-1] if text.endswith("\n") else text
    if body.endswith("\r"):
        body = body[:-1]
    trimmed = body.rstrip(" \t")
    if trimmed != body:
        peer.request("edit", [[start + len(trimmed), start + len(body), ""]])
    normalized = unicodedata.normalize("NFC", trimmed)
    if normalized != trimmed:
        peer.request("edit", [[start, start + len(trimmed), normalized]])
    peer.request("submit")


if __name__ == "__main__":
    main()
