# SPDX-License-Identifier: GPL-3.0-or-later
"""Drive the Workbench → minibuffer → Dired → file round trip in a PTY."""
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import cancel, editor, scheme


find, dired, jump, buffers = b"\x18\x06", b"\x18d", b"\x18\x0a", b"\x18b"
home = b"\x03W"

with TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    source = root / "origin.txt"
    folder = root / "docs 中文"
    sub = folder / "subfolder"
    sub.mkdir(parents=True)
    (sub / "nested-file").write_text("nested")
    (folder / ".hidden").write_text("hidden")
    target = folder / "目标 file.txt"
    target.write_text("original")
    directory = "Dired   ~/docs 中文".encode()
    prompt = "Find file: ~/docs 中文/".encode()
    # Use the personal C-x b binding, with no real history, profile or files.
    profile = root / "init.scm"
    profile.write_text((scheme / "init.scm").read_text().replace(
        "(consult-commands)", '(bind-command (consult-commands) "consult-buffer" "C-x b")'))

    with editor(source, "start", CHEZ_EDITOR_PROFILE=str(profile)) as (send, check):
        send(b"kept " + home, b"Workbench")
        send(b"", b"Actions")
        send(b"", b"Recent Files")
        send(b"", b"Projects")
        before = send(b"f", b"Find file: ~/")
        assert b"\x1b[20;1H" in before  # Last row of the 20-line editor_pty terminal.
        send(cancel, b"Cancelled")
        # A cancelled nested prompt must return to the page, where f works again.
        send(b"fdo\t", prompt)
        send(b"\r", directory)
        send(find, prompt)
        send(cancel, b"Cancelled")
        send(b"(", b" B  ")
        send(b".", b"visible")
        send(b".", b".hidden")
        send(b"s", b"Sort by")
        send(b"largest\r", b"s largest")
        send(b"/subfolder\r", b"RET open   q return")
        send(b"\t", b"nested-file")
        send(b"\r", directory + b"/subfolder")
        send(b"^", directory)
        (folder / "added-on-disk").write_text("new")
        send(b"g", b"added-on-disk")
        send(b"/" + "目标".encode() + b"\r\r", "Opened 目标 file.txt".encode())
        check(b"first ", "first original", target)
        # C-x C-j selects the visited file rather than the first directory.
        send(jump, directory)
        send(b"\r", "Opened 目标 file.txt".encode())
        send(dired, "Dired: ~/docs 中文/".encode())
        send(b"\x1b[B\r", directory + b"/subfolder")
        send(b"q", b"Cancelled")
        assert source.read_text() == "start"
        check(buffers + b"origin.txt\r", "kept start")

    with editor(source, "next") as (send, check):
        # Complete both components, then create a sibling relative to the
        # opened file rather than the process working directory.
        send(find + b"do\t", prompt)
        send("目".encode() + b"\t", prompt + target.name.encode())
        send(b"\r", b"Opened file")
        check(b"second ", "second first original", target)
        send(find + b"new note.txt\r", b"Opened file")
        check("你好".encode(), "你好", folder / "new note.txt")
        assert not (root / "new note.txt").exists()

    with editor(source, "source", initial=folder, greeting=directory) as (send, check):
        send(find + b"sub\t", b"subfolder/")
        send(b"\x7f", prompt)
        send("目".encode() + b"\t\r", b"Opened file")
        check(b"", "second first original", target)
        send(b"\x03bDired\r", directory)
        send(b"q", b"Cancelled")

print("Workbench, file completion, Dired navigation and unsaved buffer round trip passed")
