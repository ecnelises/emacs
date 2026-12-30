# SPDX-License-Identifier: GPL-3.0-or-later
"""Interactive multi-file hunk review buffer (*Proposal*) workflow."""
import json
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

from editor_pty import editor, exe, undo


def evaluate(send, forms, marker):
    send(b"\x03z:", b"Eval Scheme")
    send(forms.replace("\n", " ").strip().encode() + b"\r", marker)


def mcp(root, name, **args):
    request = {"jsonrpc": "2.0", "id": 1, "method": "tools/call",
               "params": {"name": name, "arguments": args}}
    result = subprocess.run(
        [exe, "-Q", "--mcp", root], input=json.dumps(request) + "\n",
        env=dict(os.environ, HOME=str(root), XDG_CONFIG_HOME=str(root), CHEZ_EDITOR_STATE="off"),
        capture_output=True, text=True, check=True, timeout=5)
    reply = json.loads(result.stdout)["result"]
    assert not reply["isError"], reply
    return json.loads(reply["content"][0]["text"])


def write_proposal(path, title, a_path, b_path):
    payload = {
        "title": title,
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
    }
    path.write_text(json.dumps(payload), encoding="utf-8")


with TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    a_path = root / "a.txt"
    b_path = root / "b.txt"
    prop_path = root / "proposal.json"
    a_orig = "hello\nmiddle\nworld\n"
    b_orig = "foo\nbar\n"
    b_path.write_text(b_orig, encoding="utf-8")
    write_proposal(prop_path, "Rename greetings", a_path, b_path)

    with editor(a_path, a_orig) as (send, check):
        # Scenario 1: Open 3 hunks across 2 files, reject hunk 2, apply 2/3, undo both in one step.
        send(b"\x1bxreview-proposal-file\r", b"Proposal JSON")
        screen = send(f"{prop_path}\r".encode(), b"Review proposal   3/3 hunks")
        assert b"[x] Hunk 1" in screen and b"[x] Hunk 2" in screen and b"[x] Hunk 3" in screen, screen[-800:]

        # Move to Hunk 2 and toggle it off.
        send(b"n", b"Proposed change")
        toggled = send(b" ", b"Hunk 2 rejected")
        assert b"2/3 hunks accepted" in toggled and b"[ ] Hunk 2" in toggled, toggled[-800:]

        # Apply accepted hunks across both files atomically.
        send(b"\x03\x03", b"Applied 2/3 hunks in 2 files")
        check(b"", "HELLO\nmiddle\nworld\n", a_path)
        send(b"\x18bb.txt\r", b"FOO")
        check(b"", "FOO\nbar\n", b_path)

        # Return to a.txt and run one undo: both files must revert together.
        send(b"\x18ba.txt\r", b"HELLO")
        check(undo, a_orig, a_path)
        send(b"\x18bb.txt\r", b"foo")
        check(b"", b_orig, b_path)

        # Scenario 2: Modifying a target on disk during review blocks apply with no partial edits.
        send(b"\x18ba.txt\r", b"hello")
        send(b"\x1bxreview-proposal-file\r", b"Proposal JSON")
        send(f"{prop_path}\r".encode(), b"Review proposal   3/3 hunks")
        a_path.write_text("external change\n", encoding="utf-8")
        send(b"\x03\x03", b"changed during review")
        assert a_path.read_text(encoding="utf-8") == "external change\n"
        assert b_path.read_text(encoding="utf-8") == b_orig
        send(b"q", b"Proposal cancelled")

        # Restore a.txt and verify Scheme API review-proposal! + cancel with q.
        a_path.write_text(a_orig, encoding="utf-8")
        send(b"\x18\x06a.txt\r", b"a.txt")
        evaluate(send, f"""(review-proposal! "Scheme proposal"
                             (list (list "{a_path}" #f (list '#(0 5 "HI")))))""",
                 b"Review proposal   1/1 hunks")
        send(b"\x1bxproposal-refresh\r", b"Refresh requires a proposal with base_text")
        send(b"q", b"Proposal cancelled")

        # Verify reject-all prevents empty apply, and accept-all restores count.
        send(b"\x1bxreview-proposal-file\r", b"Proposal JSON")
        send(f"{prop_path}\r".encode(), b"Review proposal   3/3 hunks")
        send(b"u", b"Rejected all 3 hunks")
        send(b"\x03\x03", b"No hunks accepted")
        send(b"a", b"Accepted all 3 hunks")
        send(b"q", b"Proposal cancelled")

    # Identical replacements from the same author at distinct base offsets.
    # Keep the target unopened until apply. Refresh only the target, never
    # the proposal JSON, which could be replaced after the user opened it.
    b_path.write_text("one cat\ntwo cat\n")
    base = mcp(root, "read_document", path=b_path.name)
    proposal = mcp(root, "prepare_proposal", path=b_path.name, expected_revision=base["revision"],
                   edits=[{"start": i, "end": i + 3, "text": "DOG", "author": "tool"}
                          for i in (4, 12)])
    prop_path.write_text(json.dumps(proposal))
    with editor(a_path, a_orig) as (send, check):
        send(b"\x1bxreview-proposal-file\r", b"Proposal JSON")
        send(f"{prop_path}\r".encode(), b"Review proposal   2/2 hunks")
        send(b" ", b"Hunk 1 rejected")
        prop_path.write_text("{}")
        b_path.write_text("新😀\none cat\ntwo cat\n")
        send(b"g", b"Refreshed proposal   1/2 hunks")
        b_path.write_text("新😀\none DOG\ntwo cat\n")
        send(b"\x03\x03", b"Press g to refresh")
        send(b"g", b"Refreshed proposal   1/1 hunks")
        b_path.write_text("新😀\none DOG\ntwo DOG\n")
        send(b"g", b"Refreshed proposal   0/0 hunks")
        send(b"\t", b"No pending choices")
        send(b" ", b"No hunks to select")
        send(b"\x03\x03", b"No hunks accepted")
        b_path.write_text("新😀\none DOG\ntwo cat\n")
        screen = send(b"g", b"Refreshed proposal   0/1 hunks")
        assert b"Changed" in screen and b"[ ] Hunk 1" in screen and b"1 pending" in screen, screen
        send(b" ", b"Hunk 1 accepted")
        send(b"\x03\x03", b"Applied 1/1 hunks")
        assert b_path.read_text() == "新😀\none DOG\ntwo cat\n"
        send(b"\x18bb.txt\r", b"two DOG")
        check(b"", "新😀\none DOG\ntwo DOG\n", b_path)
        check(undo, "新😀\none DOG\ntwo cat\n", b_path)

    # A mixed proposal may refresh the shared entry only. A plain
    # entry must never inherit a new base for its absolute offsets.
    proposal["files"].append({"path": str(a_path),
                              "edits": [{"start": 0, "end": 5, "text": "HI"}]})
    prop_path.write_text(json.dumps(proposal))
    shortcut = """(import (cf extensions))
                  (global-set-key! "C-c J" 'proposal-refresh)"""
    with editor(a_path, a_orig, shortcut) as (send, check):
        send(b"\x1bxreview-proposal-file\r", b"Proposal JSON")
        send(f"{prop_path}\r".encode(), b"Review proposal   2/2 hunks")
        send(b"n ", b"Hunk 2 rejected")
        b_path.write_text("one cat\ntwo cat\n")
        send(b"\x03J", b"Refreshed proposal   1/3 hunks")
        a_path.write_text("other\n")
        send(b"g", b"changed during review")
        send(b"a", b"Accepted all 3 hunks")
        send(b"\x03\x03", b"changed during review")
        send(b"q", b"Proposal cancelled")
        assert a_path.read_text() == "other\n" and b_path.read_text() == base["text"]

    # Two saved batches agree on one word, disagree on the other.
    # Invalid additions must not clear the current review or its choices.
    prop_path.write_text(json.dumps({"files": proposal["files"][:1]}))
    more = root / "more.json"
    batch = mcp(root, "prepare_proposal", path=b_path.name, expected_revision=base["revision"],
                edits=[{"author": "peer", "start": 4, "end": 7, "text": "FOX"},
                       {"author": "peer", "start": 12, "end": 15, "text": "DOG"}])
    more.write_text(json.dumps(batch))
    with editor(a_path, a_orig, size=(32, 110)) as (send, check):
        send(b"\x1bxreview-proposal-file\r", b"Proposal JSON")
        send(f"{prop_path}\r".encode(), b"Review proposal   2/2 hunks")
        send(b"A", b"Proposal JSON")
        screen = send(f"{more}\r".encode(), b"Merged proposal   0/3 hunks")
        assert b'"peer" "tool"' in screen and b"Conflict" in screen, screen
        send(b"n ", b"Hunk 2 accepted")
        more.write_text(json.dumps({"files": [proposal["files"][1]]}))
        send(b"A", b"Proposal JSON")
        send(f"{more}\r".encode(), b"New batches require base_text")
        send(b"a", b"Accepted independent hunks")
        send(b"\x03\x03", b"Applied 2/3 hunks")
        send(b"\x18bb.txt\r", b"one FOX")
        check(b"", "one FOX\ntwo DOG\n", b_path)
        check(undo, base["text"], b_path)

    # Each disputed word counts once. Jump from inside a group in both
    # directions, then keep the current text and visit the other dispute.
    choices = mcp(root, "prepare_proposal", path=b_path.name, expected_revision=base["revision"],
                  edits=[{"author": "tool", "start": 0, "end": 3, "text": "ONE"}] +
                        [{"author": author, "start": i, "end": i + 3, "text": text}
                         for i in (4, 12) for author, text in (("tool", "DOG"), ("peer", "FOX"))])
    prop_path.write_text(json.dumps(choices))
    with editor(a_path, a_orig, size=(36, 112)) as (send, check):
        send(b"\x1bxreview-proposal-file\r", b"Proposal JSON")
        screen = send(f"{prop_path}\r".encode(), b"Review proposal   1/5 hunks")
        assert b"2 pending" in screen, screen
        send(b"\t", b"Pending choice at hunk 2")
        send(b"n\x1b[Z", b"Pending choice at hunk 4")
        send(b"\t", b"Pending choice at hunk 2")
        screen = send(b"nk", b"Kept current text")
        assert b"1 pending" in screen and b"Kept" in screen, screen
        send(b"g", b"Refreshed proposal   1/5 hunks")
        send(b"n ", b"Hunk 5 accepted")
        send(b"\t", b"No pending choices")
        # A retry preserves "keep". A new alternative reopens only that
        # range, even if another accepted choice moves down a row.
        send(b"A", b"Proposal JSON")
        send(f"{prop_path}\r".encode(), b"Merged proposal   2/5 hunks")
        send(b"\t", b"No pending choices")
        third = mcp(root, "prepare_proposal", path=b_path.name, expected_revision=base["revision"],
                    edits=[{"author": "third", "start": 4, "end": 7, "text": "HEN"}])
        more.write_text(json.dumps(third))
        send(b"A", b"Proposal JSON")
        screen = send(f"{more}\r".encode(), b"Merged proposal   2/6 hunks")
        assert b"1 pending" in screen and b"Changed" in screen, screen
        send(b"\t", b"Pending choice at hunk 2")
        send(b"k", b"Kept current text. No pending choices")
        send(b"a", b"Accepted independent hunks")
        send(b"\x03\x03", b"Applied 2/6 hunks")
        send(b"\x18bb.txt\r", b"two FOX")
        check(b"", "ONE cat\ntwo FOX\n", b_path)
        check(undo, base["text"], b_path)

print("Multi-file proposal review, refresh, atomic undo and revision guards passed")
