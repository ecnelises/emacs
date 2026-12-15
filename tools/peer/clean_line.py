# SPDX-License-Identifier: GPL-3.0-or-later
"""Clean a line with peer v1 or compare two independent variants with v2."""
import json
import sys
import unicodedata


def exchange(frame):
    data = json.dumps(frame, ensure_ascii=False, separators=(",", ":")).encode()
    if len(data) >= 65536:
        raise ValueError("request too large")
    sys.stdout.buffer.write(data + b"\n")
    sys.stdout.buffer.flush()
    reply = sys.stdin.buffer.readline(65537)
    if len(reply) > 65536 or not reply.endswith(b"\n"):
        raise ValueError("incomplete reply")
    result = json.loads(reply)
    if result[0] != frame[0]:
        raise ValueError("out-of-order reply")
    return result


class Peer:
    def __init__(self):
        self.sequence = 0
        self.revision = 1  # hello carries the protocol version
        self.request("hello")

    def request(self, operation, *args):
        frame = [self.sequence, operation, self.revision, *args]
        _, self.revision, self.cursor, self.size, value = exchange(frame)
        self.sequence += 1
        return value


def changes(start, text):
    body = text[:-1] if text.endswith("\n") else text
    if body.endswith("\r"):
        body = body[:-1]
    trimmed = body.rstrip(" \t")
    trim = [[start + len(trimmed), start + len(body), ""]] if trimmed != body else []
    normalized = unicodedata.normalize("NFC", trimmed)
    nfc = [[start, start + len(trimmed), normalized]] if normalized != trimmed else []
    return trim, nfc


def main():
    peer = Peer()
    start, end = peer.request("line")
    text = "".join(peer.request("read", i, min(end, i + 8192))
                   for i in range(start, end, 8192))
    for edits in changes(start, text):
        if edits:
            peer.request("edit", edits)
    peer.request("submit")


def compare():
    """Use two host-supplied branches. Slot 0 trims, slot 1 also normalizes."""
    _, slots = exchange([0, "hello", 2])
    if len(slots) != 2:
        raise ValueError("expected two slots")
    sequence = 0

    def batch(*operations):
        nonlocal sequence
        sequence += 1
        requests = [[i, op, slots[i][1], *args] for i, op, *args in operations]
        _, replies = exchange([sequence, "batch", requests])
        if [r[0] for r in replies] != [q[0] for q in requests]:
            raise ValueError("unexpected slots")
        for reply in replies:
            i, _, _, _, value = reply
            if isinstance(value, list) and value[0] == "error":
                raise ValueError(value[1])
            slots[i] = reply
        return [r[4] for r in replies]

    spans = batch((0, "line"), (1, "line"))
    texts = [[], []]
    for offset in range(0, max(b - a for a, b in spans), 4096):
        reads = [(i, "read", a + offset, min(b, a + offset + 4096))
                 for i, (a, b) in enumerate(spans) if a + offset < b]
        for request, text in zip(reads, batch(*reads)):
            texts[request[0]].append(text)
    plans = [changes(a, "".join(texts[i])) for i, (a, _) in enumerate(spans)]
    trims = [(i, "edit", trim) for i, (trim, _) in enumerate(plans) if trim]
    if trims:
        batch(*trims)
    if plans[1][1]:
        batch((0, "submit"), (1, "edit", plans[1][1]))
        batch((1, "submit"))
    else:
        batch((0, "submit"), (1, "discard"))


if __name__ == "__main__":
    if sys.argv[1:] in (["--compare"], ["--v2"]):
        compare()
    elif sys.argv[1:] in ([], ["--v1"]):
        main()
    else:
        sys.exit("usage: clean_line.py [--v1|--compare|--v2]")
