# SPDX-License-Identifier: GPL-3.0-or-later
"""Physical TAB, live faces and point/revision tracking in a real PTY."""
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, undo, redo, cancel


def evaluate(form, expected):
    send(b"\x03z:", b"Eval Scheme")
    return send(form.replace("\n", " ").encode() + b"\r", expected)


with TemporaryDirectory() as tmp:
    root = Path(tmp)
    path = root / "daily.org"
    source = "* Header😀\r\nbody\r\n** Child\r\nchild text\r\n* Next\r\n"
    with editor(path, source) as (send, check):
        send(b"\x08k\t", b"*Help*")
        page = send(b"q", b"Cancelled")
        assert b"org-cycle" in page
        rolled = send(b"\t", b"Subtree folded")
        assert "…".encode() in rolled and b"* Next" in rolled and b"Child" not in rolled
        children = send(b"\t", b"Showing children")
        assert b"** Child" in children and b"child text" not in children
        assert b"child text" in send(b"\t", b"Subtree expanded")
        send(b"\x1b[Z", b"Org overview")
        send(b"\x1b[Z", b"All headings")
        send(b"\x1b[Z", b"All text visible")
        send(b"\t", b"Subtree folded")
        check(b"\x0e!", source.replace("* Next", "!* Next"))
        check(undo, source)
        # A search may move point inside a hidden subtree. It must
        # reveal the match without adding an undo step or editing bytes.
        revealed = send(b"\x13child text\r", b"Match 1/1")
        assert b"\x1b[7mchild text" in revealed
        assert path.read_bytes() == source.encode()
        send(cancel + b"\x1bxorg-show-all\r", b"All text visible")
        send(b"\x18\x13", b"Saved")
    with editor(path, "*\n** child\nbody\n* second\nmore") as (send, check):
        folded = send(b"\x1b[Z", b"Org overview")
        assert b"* second" in folded and b"child" not in folded
        check(b"\x0e!", "*\n** child\nbody\n!* second\nmore")
    with editor(path, "* Header\nbody\n* Next\n") as (send, check):
        send(b"\t", b"Subtree folded")
        check(b"\x04\x0e!", " Header\n!body\n* Next\n")
    with editor(path, "* Header\nbody\n* Next\n") as (send, check):
        send(b"\t", b"Subtree folded")
        send(b"\x18\x17plain.txt\r", b"Saved")
        check(b"\x0e!", "* Header\n!body\n* Next\n", root / "plain.txt")
        assert path.read_bytes() == b"* Header\nbody\n* Next\n"
    with editor(path, "| a|b |\n") as (send, check):
        check(b"\t", "| a | b |\n")
        check(b"\x1b[Z", "| a | b |\n")
        check(undo, "| a|b |\n")
    print("Org TAB, global overview, navigation, search, table and CRLF passed")
    with editor(root / "scratch.txt", "红😀xyz") as (send, check):
        paint = evaluate("""(begin (define-face! 'review 'warning 'underline 'background)
                          (overlay-put! 'note 2 4 'review))""", b"=> note")
        assert b"\x1b[4m" in paint and b"\x1b[48;5;" in paint
        send(b"!", b"1:2")
        evaluate("(begin (overlay-clear!) (error 'test (string-append \"Hold\" \" on\")))", b"Hold on")
        send(b"\x06\x06", b"1:4")
        evaluate("(overlays-at-point)", b"=> ((note 3 5 review))")
        evaluate("(overlay-put! 'front 3 4 'error)", b"=> front")
        evaluate("(overlays-at-point)", b"=> ((front 3 4 error) (note 3 5 review))")
        check(b"\x04", "!红😀yz")
        evaluate("(overlays-at-point)", b"=> ()")
        check(undo + undo, "红😀xyz")
        send(b"\x1bxrenderer-status\r", b"Metal requires Cocoa")
    print("Layering, rebasing, failed evaluation and overlay invalidation passed")
    # Equal characters on both sides make the minimal text diff ambiguous.
    # Forward, undo and redo must track the actual edit even after motion.
    with editor(root / "repeat.txt", "aaaa") as (send, check):
        evaluate("(overlay-put! 'flag 0 1 'warning)", b"=> flag")
        send(b"a\x01", b"1:2")
        evaluate("(overlays-at-point)", b"=> ()")
        send(b"\x06", b"1:2")
        evaluate("(overlays-at-point)", b"=> ((flag 1 2 warning))")
        send(undo, b"1:1")
        evaluate("(overlays-at-point)", b"=> ((flag 0 1 warning))")
        send(redo, b"1:2")
        evaluate("(overlays-at-point)", b"=> ((flag 1 2 warning))")
        check(undo, "aaaa")

    # The debugger gets a literal argv and its own resumable PTY. Loading
    # an executable must not run it or expand a project name in the shell.
    binary = root / "debug $HOME 'demo'; touch oops"
    binary.write_text("#!/bin/sh\nexit 6\n")
    binary.chmod(0o700)
    lldb = root / "lldb"
    lldb.write_text("""#!/bin/sh
set -eu
test "$1" = --no-lldbinit
test "$2" = --file
test "$3" = "$EXPECTED"
echo $$ >> debugger-launches
echo Debugger-ready
read line
test "$line" = quit
""")
    lldb.chmod(0o700)
    with editor(root / "main.cpp", "int main() {}\n", PATH=f"{root}:/usr/bin:/bin",
                EXPECTED=str(binary.resolve())) as (send, check):
        for i in range(2):
            send(b"\x03lb", b"Debug executable")
            send(str(binary).encode() + b"\r", b"Debugger-ready")
            send(b"quit\r" if i else b"\x1d", b"Shell exited" if i else b"Terminal hidden")
        assert len((root / "debugger-launches").read_text().splitlines()) == 1
        assert not (root / "oops").exists()
    print("Debugger selection, literal argv and terminal resume passed")
