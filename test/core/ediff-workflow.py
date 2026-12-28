# SPDX-License-Identifier: GPL-3.0-or-later
"""Drive Ediff through its control pane and inspect live and saved buffers."""
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, undo, save


def mx(name):
    return b"\x1bx" + name.encode() + b"\r"


def select(*items):
    return b"".join(bytes(file) + b"\r" for file in items)


with TemporaryDirectory(prefix="rev-ediff-") as temp:
    root = Path(temp)
    a, b, c, out = [root / f"{name}.txt" for name in ("first", "second", "base", "merge")]
    start = mx("ediff-files") + select(a, b)
    left = "equal\nHi\nsplit\nleft\nend"
    right = "equal\n🌙你好\n额外\nsplit\nright\nend"
    b.write_text(right)
    with editor(a, left, size=(35, 160)) as (send, check):
        screen = send(start, b"Difference 1/2")
        assert "🌙你好".encode() in screen and b"Hi" in screen
        send(b"=", b"inline changes")
        send(b"b", b"Copied B to A")
        send(b"n", b"Difference 2/2")
        send(b"b", b"Copied B to A")
        assert a.read_text() == left and b.read_text() == right
        send(b"u", b"Restored original difference")
        send(b"q", b"Ediff closed")
        check(b"", right.replace("right", "left"))
        check(undo, right)
        check(undo, right.replace("right", "left"))
        check(undo, left)
    print("Two-pane comparison, character refinement, shifted copies, restore and undo passed")
    # Reviewing a difference must not turn the highlighted hunk into the
    # next insertion point or discard the source's active region.
    with editor(a, left, size=(35, 160)) as (send, check):
        send(b"\x05" + start, b"Difference 1/2")
        send(b"n", b"Difference 2/2")
        send(b"q", b"Ediff closed")
        check(b"!", left.replace("equal", "equal!"))
    with editor(a, left, size=(35, 160)) as (send, check):
        send(b"\x00\x05" + start, b"Difference 1/2")
        send(b"q", b"Ediff closed")
        check(b"\x17", left[5:])
    with editor(a, "old\n", size=(35, 150)) as (send, check):
        send(mx("ediff-current-file"), b"No differences")
        send(b"X" + mx("ediff-current-file"), b"Difference 1/1")
        send(b"a", b"On-disk snapshot is read-only")
        send(b"b", b"Copied B to A")
        send(b"g", b"No differences")
        check(b"", "old\n")
        check(undo, "Xold\n")
        check(undo, "old\n")
    with editor(a, "old\n") as (send, check):
        send(b"X" + mx("ediff-current-file"), b"Difference 1/1")
        a.write_text("changed on disk\n")
        send(b"b", b"File changed on disk")
        send(b"q", b"Ediff closed")
        assert a.read_text() == "changed on disk\n"
        a.write_text("old\n")
        check(undo, "old\n")
    print("Comparison against disk, read-only snapshot, external change and refresh passed")
    b.write_text("b\n")
    with editor(a, "a\n") as (send, check):
        send(start, b"Difference 1/1")
        send(b"\x18o\x1b>X\x18o\x18oa", b"Source changed")
        send(b"g", b"Difference 1/1")
        send(b"a", b"Copied A to B")
        send(b"wb", b"Saved 1 buffer")
        assert b.read_text() == "a\nX", b.read_text()
        send(b"q", b"Ediff closed")
        check(b"", "a\nX")
    with editor(a, "alpha\n") as (send, check):
        send(b"\x18\x06" + select(b) + mx("ediff-buffers") + b"first\rsecond\r", b"Difference 1/1")
        send(b"a", b"Copied A to B")
        send(b"ra", b"No change")
        send(b"rb", b"Restored original difference")
        send(b"q", b"Ediff closed")
        check(b"", "a\nX", b)
    print("Rescan after peer edit, guarded copy, save one side, buffer selection and layout restoration passed")
    b.write_text("two\n")
    c.write_text("base\n")
    with editor(a, "one\n", size=(34, 150)) as (send, check):
        send(mx("ediff-files3") + select(a, b, c), b"Difference 1/1")
        send(b"ca", b"Copied C to A")
        send(b"q", b"Ediff closed")
        check(b"", "base\n")
        check(undo, "one\n")
    with editor(a, "one\n") as (send, check):
        send(mx("ediff-merge-files-with-ancestor") + select(a, b, c), b"Merged with 1 conflicts")
        send(b"\x03^l\x18\x17" + select(out), b"Saved")
        assert out.read_text() == "two\n" and a.read_text() == "one\n" and c.read_text() == "base\n"
    out = root / "clean.txt"
    c.write_text("A\nB\nC\n")
    b.write_text("a\nB\nc\n")
    with editor(a, "header\nA\nb\nC\n") as (send, check):
        send(mx("ediff-merge-files-with-ancestor") + select(a, b, c), b"Merged with 0 conflicts")
        send(b"\x18\x17" + select(out), b"Saved")
        assert out.read_text() == "header\na\nb\nc\n", out.read_text()
    print("Three-way copy, conflicting and automatically disjoint merges passed")
