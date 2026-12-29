# SPDX-License-Identifier: GPL-3.0-or-later
"""Send SGR mouse reports to the Linux terminal host."""
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, undo


def mouse(x, y, button=0, end="M"):
    return f"\x1b[<{button};{x};{y}{end}".encode()


def click(x, y):
    return mouse(x, y) + mouse(x, y, end="m")


def drag(x, y, end_x, end_y):
    return mouse(x, y) + mouse(end_x, end_y, 32) + mouse(end_x, end_y, end="m")


with TemporaryDirectory() as tmp:
    root = Path(tmp)
    path = root / "main.txt"
    original = "head\n文😀é\tZ\r\nlast"
    with editor(path, original, greeting=b"\x1b[?1006h\x1b[?1002h",
                on_exit=b"\x1b[?1002l\x1b[?1006l") as (send, check):
        send(b"", b"C-x C-s save")
        check(click(5, 2) + b"!", "head\n文😀!é\tZ\r\nlast")
        check(undo + click(9, 2) + b"!", "head\n文😀é\t!Z\r\nlast")
        check(undo + drag(4, 3, 2, 3) + b"!", "head\n文😀é\tZ\r\nl!t")
        check(undo + drag(3, 1, 5, 2) + b"!", "he!é\tZ\r\nlast")
        check(undo + click(80, 2) + b"!", "head\n文😀é\tZ!\r\nlast")
        send(b"\x1bxxterm-mouse-mode\r", b"\x1b[?1002l\x1b[?1006l")
        check(click(1, 1) + b"?", "head\n文😀é\tZ!?\r\nlast")
        send(b"\x1bxxterm-mouse-mode\r", b"\x1b[?1006h\x1b[?1002h")
        check(click(1, 1) + b"\x1b[<1;9999999;1M" + b"!", "!head\n文😀é\tZ!?\r\nlast")
    with editor(root / "main.py", "alpha\nbeta\n") as (send, check):
        # Three columns for the gutter. Right pane starts at column 67.
        check(click(6, 1) + b"!", "al!pha\nbeta\n")
        check(undo + b"\x183" + click(71, 2) + b"!", "alpha\nb!eta\n")
        check(click(1, 1) + b"?", "?alpha\nb!eta\n")
    with editor(path, "中文café! 😀\r\nlast") as (send, check):
        original = "中文café! 😀\r\nlast"
        check(click(6, 1) * 2 + b"!", "中文!! 😀\r\nlast")
        check(undo + click(2, 1) * 2 + b"!", "!café! 😀\r\nlast")
        check(undo + click(11, 1) * 2 + b"!", "中文café! !\r\nlast")
        check(undo + click(1, 1) * 3 + b"!", "!last")
        check(undo + click(6, 1) * 2 + b"\x1bw" + mouse(5, 2, 1), original + "café")
    with editor(root / "tasks.org", "* Parent\n- [ ] Review\n* Last\n") as (send, check):
        # Two virtual columns precede the checkbox list.
        check(click(6, 2), "* Parent\n- [X] Review\n* Last\n")
        check(undo + click(1, 1) + b"\t" + click(3, 2) + b"!", "* Parent\n- [ ] Review\n* !Last\n")
    lines = [f"line {n}\n" for n in range(60)]
    with editor(path, "".join(lines)) as (send, check):
        check(mouse(2, 3, 65) + click(1, 1) + b"!", "".join(lines[:3]) + "!" + "".join(lines[3:]))
        check(undo + mouse(2, 3, 64) + click(1, 1) + b"!", "!" + "".join(lines))
    with editor(path, "abc") as (send, check):
        # Click the space between 2 and 4 in the minibuffer. Use the
        # actual title width so this stays independent of its wording.
        prompt = send(b"\x1b:(+ 2 4)", b"(+ 2 4)")
        before = prompt.rsplit(b"\x1b[2K", 1)[-1]
        send(click(len(before) + 6, 20) + b"1\r", b"16")
        send(b"\x1bxend-of-buffer", b"Filter: end-of-buffer")
        check(click(1, 1) + b"!", "abc!")
        send(b"\x18\x06", b"Find file")
        send(b"tasks.org", b"tasks.org")
        send(click(2, 19), b"2/2")
        check(click(1, 1) + b"!", "!* Parent\n- [ ] Review\n* !Last\n", root / "tasks.org")
    print("Mouse tracking, split panes, wide text, drag, folds, wheel, list and path clicks passed")
