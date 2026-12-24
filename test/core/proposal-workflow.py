# SPDX-License-Identifier: GPL-3.0-or-later
"""Interactive multi-file hunk review buffer (*Proposal*) workflow."""
import json
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, undo


def evaluate(send, forms, marker):
    send(b"\x03z:", b"Eval Scheme")
    send(forms.replace("\n", " ").strip().encode() + b"\r", marker)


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
        send(b"q", b"Proposal cancelled")

        # Verify reject-all prevents empty apply, and accept-all restores count.
        send(b"\x1bxreview-proposal-file\r", b"Proposal JSON")
        send(f"{prop_path}\r".encode(), b"Review proposal   3/3 hunks")
        send(b"u", b"Rejected all 3 hunks")
        send(b"\x03\x03", b"No hunks accepted")
        send(b"a", b"Accepted all 3 hunks")
        send(b"q", b"Proposal cancelled")

print("Multi-file hunk proposal review, atomic undo and revision guard passed")
