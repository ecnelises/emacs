# SPDX-License-Identifier: GPL-3.0-or-later
"""New buffers inherit a directory, keep their own names and leave files alone."""
from pathlib import Path
from tempfile import TemporaryDirectory
from editor_pty import editor, cancel, save

switch, close, find = b"\x18b", b"\x18k", b"\x18\x06"


def command(name):
    return b"\x1bx" + name.encode() + b"\r"


with TemporaryDirectory() as tmp:
    root = Path(tmp)
    path = root / "file.txt"
    (root / "sub").mkdir()
    source = root / "sub/main.txt"
    source.write_text("sub")
    with editor(path, "main") as (send, check):
        send(switch + cancel, b"Cancelled")
        send(switch + b"\r", b"New buffer: *scratch*")
        send(switch + b"\r", b"1/2")
        send(close, b"Buffer closed")
        send(b"discard" + close + b"yes\r", b"scheme  *scratch*")
        send(b"\x08m", b"Major mode    scheme")
        send(b"q", b"Cancelled")
        assert path.read_text() == "main"
    with editor(path, "main") as (send, check):
        send(find + b"sub/main.txt\r", b"2/2")
        send(switch + b"new.py\r", b"New buffer: new.py")
        send(command("rename-buffer") + b"file.txt\r", b"Buffer name in use")
        send(command("rename-buffer") + b"Draft\r", b"Buffer renamed: Draft")
        send(command("generate-new-buffer") + b"Draft\r", b"New buffer: Draft<2>")
        send(b"foo" + close + b"no\r", b"Type yes")
        send(close + b"yes\r", b"Buffer closed")
        send(b"Note" + save, b"Save as new file")
        send(b"saved.txt\r", b"Saved")
        assert (root / "sub/saved.txt").read_text() == "Note"
        assert not (root / "saved.txt").exists() and not (root / "sub/new.py").exists()
        send(switch + b"file.txt\r", b"1/3")
        send(switch + b"main.txt\r", b"2/3")
        send(command("kill-current-buffer"), b"Buffer closed")
        check(b"!", "!main")
        assert source.read_text() == "sub"
        send(b"\x184bnotes\r", b"notes")
        check(b"\x18o?", "!?main")
    with editor(path, "main") as (send, check):
        send(command("rename-buffer") + b"Work\r", b"text  Work  " + bytes(path))
        check(b"!", "!main")
        assert not (root / "Work").exists()
        send(find + b"file.txt\r", b"Opened file")
        send(switch, b"1 - Work  text")
        send(cancel, b"Cancelled")
    print("Scratch fallback, MRU, unique names, save directory and other window passed")
