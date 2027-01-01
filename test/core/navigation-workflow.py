# SPDX-License-Identifier: GPL-3.0-or-later
"""Drive the Workbench → minibuffer → Dired → file round trip in a PTY."""
from pathlib import Path
import re
from tempfile import TemporaryDirectory

from editor_pty import cancel, editor, scheme


find, dired, jump, buffers = b"\x18\x06", b"\x18d", b"\x18\x0a", b"\x18b"
home = b"\x03W"

with TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    entries = root / "entries"
    entries.mkdir()
    (entries / "a.txt").touch()
    (entries / "b.txt").touch()
    with editor(root / "origin.txt", "", initial=entries, greeting=b"Dired   ~/entries") as (send, _):
        screen = send(b"nD", b"Type yes")
        assert re.search(rb"\x1b\[7m[^\x1b]*b\.txt +\x1b\[0m", screen), screen
        assert b'Move 1 file(s) to .rev-trash? ("b.txt")' in screen, screen
        send(b"yes\r", b"Moved 1 files")
        assert (entries / "a.txt").exists() and not (entries / "b.txt").exists()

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
        grid = send(b"", b"Recent Files")
        assert b"\x1b[7ma  Agenda" in grid
        assert b"Open TODOs" in grid.split(b"Agenda", 1)[1].split(b"\x1b[2K", 1)[0]
        send(b"", b"Projects")
        send(b"\t", b"\x1b[7mo  Open TODOs")
        send(b"\x01", b"\x1b[7ma  Agenda")
        before = send(b"f", b"Find file: ~/")
        assert b"\x1b[20;1H" in before  # Last row of the 20-line editor_pty terminal.
        send(cancel, b"Cancelled")
        # A cancelled nested prompt must return to the page, where f works again.
        send(b"fdo\t", prompt)
        send(b"\r", directory)
        send(find, prompt)
        send(cancel, b"Cancelled")
        # Dired is an ordinary read-only buffer named after the directory.
        send(b"(", b" B  ")
        send(b".", b".hidden")
        send(b".", directory)
        send(b"s", b"Sort by")
        send(b"largest\r", directory)
        send(b"/subfolder\r", b"At subfolder")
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
        send(b"q", b"Previous buffer")
        assert source.read_text() == "start"
        check(buffers + b"origin.txt\r", "kept start")

    # Use the default C-x b here. Consult also has page launchers, which
    # could otherwise hide an accidentally killed or recreated dashboard.
    with editor(source, "start") as (send, check):
        send(home, b"Actions")
        selected = b"\x1b[7mo  Open TODOs"
        send(b"\t", selected)
        send(b"q", b"Cancelled")
        send(buffers, b"*Workbench*")
        send(b"workbench\r", selected)
        listing = send(b"\x18\x02", b"Buffers 3 (opened)")
        assert b"\x1b[2K   *Workbench*" in listing and b"\x1b[2K   *Ibuffer*" in listing
        send(b"q", b"Previous buffer")
        send(buffers, b"*Ibuffer*")
        send(b"ibuffer\r/Workbench\r", b"Buffers 1 (opened)")
        send(b"\r", b"Visited buffer")
        send(b"\x18k", b"start")
        # Reuse Ibuffer and its filter. Killing Workbench removes the row.
        send(b"\x18\x02", b"Buffers 0 (opened)")
        send(b".", b"Buffers 2 (opened)")
        send(b"q", b"Previous buffer")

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

    with editor(source, "source", initial=folder, greeting="~/docs 中文:".encode()) as (send, check):
        send(find + b"sub\t", b"subfolder/")
        send(b"\x7f", prompt)
        send("目".encode() + b"\t\r", b"Opened file")
        check(b"", "second first original", target)
        send("\x03bdocs 中文\r".encode(), b"dired  docs")
        send(b"q", b"Previous buffer")

print("Workbench, file completion, Dired navigation and unsaved buffer round trip passed")

with TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    source = root / "origin.txt"
    folder = root / "batch"
    folder.mkdir()
    copies = folder / "copies"
    moves = folder / "moved"
    copies.mkdir()
    moves.mkdir()
    a = folder / "a.bin"
    b = folder / "b 中文.bin"
    skipped = folder / "skip.bin"
    a.write_bytes(b"\x00\xff")
    a.chmod(0o700)
    b.write_bytes(b"second")
    skipped.write_bytes(b"unchanged")
    with (folder / "big.dat").open("wb") as large:
        large.truncate(12345678)
    link = folder / "linked"
    link.symlink_to(a)
    into = b"copies\r"
    marks = b"l.bin !skip\r*"
    with editor(source, "origin", CHEZ_EDITOR_STATE=str(root / "state")) as (send, check):
        listing = send(dired + b"batch\r", b"Dired   ~/batch")
        assert b"linked@" in listing and b"2B   " in listing and b"a.bin" in listing
        details = send(b"(", b"linked@")
        assert re.search(rb"-rwx------ +2 B ", details), details
        # Permissions stay flush left. A longer size must not move the
        # first filename cell. Prefixes of these regular rows are ASCII.
        names = [b"a.bin", b.name.encode(), b"big.dat"]
        assert all(name in details for name in names), details
        columns = [len(details.split(name)[0].rsplit(b"\x1b[2K", 1)[-1]) for name in names]
        assert len(set(columns)) == 1, columns
        send(b"soldest\r", b"Dired   ~/batch")
        send(b"ssmallest\r", b"Dired   ~/batch")
        send(b"/linked\r\r", b"Symbolic link")
        send(marks, b"2 visible marked, 0 hidden")
        send(b"lskip\r", b"0 visible marked, 2 hidden")
        send(b"C", b"All marks hidden")
        send(b"l.bin !skip\r", b"2 visible marked")
        send(b"C" + into, b"Type yes")
        send(b"no\r", b"Cancelled")
        assert not list(copies.iterdir())
        # A late conflict on the second file must stop both writes.
        send(b"C" + into, b"Type yes")
        conflict = copies / b.name
        conflict.write_bytes(b"another writer")
        send(b"yes\r", b"Destination already exists")
        assert conflict.read_bytes() == b"another writer" and not (copies / a.name).exists()
        conflict.unlink()
        send(b"C" + into, b"Type yes")
        b.write_bytes(b"changed")
        send(b"yes\r", b"Source file changed")
        assert not list(copies.iterdir())
        # Refresh does not silently transfer the old mark to a new version.
        send(b"g", b"*!")
        send(b"C" + into, b"Source file changed")
        send(b"U*", b"2 visible marked")
        send(b"C" + into + b"yes\r", b"Copied 2 files")
        assert (copies / a.name).read_bytes() == b"\x00\xff"
        assert (copies / a.name).stat().st_mode & 0o777 == 0o700
        assert (copies / b.name).read_bytes() == b"changed"
        assert not (copies / skipped.name).exists()
        send(b"t", b"2 visible marked")
        send(b"Rmov\t\ryes\r", b"Moved 2 files")
        assert {x.name for x in moves.iterdir()} == {a.name, b.name}
        assert not a.exists() and not b.exists() and link.is_symlink()
        assert skipped.read_bytes() == b"unchanged"
        send(b"L", b"skip.bin")
        send(b"q", b"Previous buffer")
        check(b"", "origin")
    # Expanded directories can contribute the same basename. The flattened
    # destination must be unique even before asking for confirmation.
    with editor(source, "origin") as (send, check):
        send(dired + b"batch\r/copies\r\t", b"a.bin")
        send(b"/moved\r\t", b"b ")
        send(b"la.bin\r*", b"2 visible marked")
        send(b"C..\r", b"Duplicate destination name")
        assert not (root / "a.bin").exists()
        send(b"q", b"Previous buffer")
    (root / "another-link").hardlink_to(copies / b.name)
    with editor(source, "origin") as (send, check):
        send(dired + b"batch/copies\r*", b"2 visible marked")
        send(b"R..\r", b"Rename requires an owned file with one link")
        assert (copies / a.name).is_file() and not a.exists()
        send(b"q", b"Previous buffer")
    # Moving an open source would break the workspace's file identity.
    with editor(moves / a.name, "open") as (send, check):
        send(jump + b"*", b"2 visible marked")
        send(b"R..\r", b"already open")
        assert (moves / a.name).read_bytes() == b"open" and not a.exists()
        send(b"q", b"Previous buffer")
    # Dired is a buffer: isearch moves point, C-x C-j reuses the listing,
    # and two panes can show two directories at once.
    with editor(source, "origin") as (send, check):
        send(dired + b"batch\r", b"Dired   ~/batch")
        send(b"\x13skip\r\r", b"Opened skip.bin")
        send(jump, b"Dired   ~/batch")
        both = send(b"\x182\x18dcopies\r", b"Dired   ~/batch/copies")
        assert b"~/batch/copies:" in both and b"dired  batch" in both, both
        send(b"\x18\x13", b"No changes need to be saved")
        send(b"\x1bxdired-mark\r", b"1 visible marked")
print("Dired metadata, persistent filters, marks, batch copy and guarded move passed")

with TemporaryDirectory() as tmp:
    import gzip
    root=Path(tmp)
    folder=root/"group"
    folder.mkdir()
    a,b=folder/"alpha",folder/"bravo"
    a.write_text("first")
    b.write_text("second")
    start,finish,abort=b"\x18\x11",b"\x03\x03",b"\x03\x0b"
    with editor(root/"main.txt","keep", CHEZ_EDITOR_STATE=str(root/"state")) as (send,check):
        screen = send(dired+b"group\r"+start,b"Wdired. Edit filenames")
        assert b"*Wdired*" not in screen, screen[-400:]
        assert b"group" in screen, screen[-400:]
        send(b"\x18hbravo\ralpha"+finish,b"Rename 2 file")
        send(b"yes\r",b"Renamed 2 files")
        assert a.read_text()=="second" and b.read_text()=="first"
        send(b"zyes\r", b"Restored original names")
        assert a.read_text()=="first" and b.read_text()=="second"
        send(b"W\x18hbravo\rbravo"+finish,b"Destination already exists")
        send(abort,b"Directory edits cancelled")
        send(b"W\x18hnew-a\rnew-b"+finish,b"Rename 2 file")
        b.write_text("outside")
        send(b"yes\r", b"Source changed")
        assert b.read_text()=="outside" and a.read_text()=="first" and not (folder/"new-a").exists()
        send(abort,b"Directory edits cancelled")
        send(b"/alpha\rM600\ryes\r",b"Changed permissions on 1 file")
        assert a.stat().st_mode & 0o777 == 0o600
        send(b"/alpha\rZyes\r",b"Wrote copies of 1 file")
        assert gzip.decompress((folder/"alpha.gz").read_bytes())==a.read_bytes()
        send(b"/bravo\rd",b"Flagged for deletion")
        send(b"xno\r",b"Cancelled")
        assert b.exists() and not (folder/".rev-trash").exists()
        send(b"xyes\r",b"Moved 1 files to .rev-trash")
        assert not b.exists() and list((folder/".rev-trash").glob("*/bravo"))
        send(b"zyes\r",b"Restored original names")
        assert b.read_text()=="outside"
        send(b"/alpha.gz\rZ",b"Destination already exists")
        send(b"q", b"Previous buffer")
        check(b"!", "!keep")
    assert not list(folder.glob(".rev-rename*"))

# Renames change ctime even when rolled back. Retry should trust the
# editor's own verified moves, without accepting an outside modification.
with TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    folder = root / "names"
    folder.mkdir()
    (folder / "alpha").write_bytes(b"one")
    (folder / "bravo").write_bytes(b"two")
    start, finish = b"W\x18h", b"\x03\x03"

    def expect_names(first, second, a=b"one"):
        assert {p.name: p.read_bytes() for p in folder.iterdir()} == {first: a, second: b"two"}

    with editor(root / "file", "ok", CHEZ_EDITOR_STATE=str(root / "state")) as (send, check):
        send(dired + b"names\r", b"Dired   ~/names")
        send(start + b"new-a\rnew-b" + finish + b"yes\r", b"Renamed 2 files")
        # A name over NAME_MAX fails on publication after the first file
        # has already been moved out of the private staging directory.
        send(start + b"tmp-a\r" + b"B" * 260 + finish, b"Type yes")
        send(b"yes\r", b"Cannot publish")
        expect_names("new-a", "new-b")
        send(b"\x18hfinal-a\rfinal-b" + finish + b"yes\r", b"Renamed 2 files")
        expect_names("final-a", "final-b")
        send(b"zyes\r", b"Restored original names")
        expect_names("new-a", "new-b")
        send(b"zyes\r", b"Restored original names")
        expect_names("alpha", "bravo")
        # A change between the two operations must remain visible to
        # the older undo even after undoing the second operation.
        send(start + b"new-a\rnew-b" + finish + b"yes\r", b"Renamed 2 files")
        (folder / "new-a").write_bytes(b"outside")
        send(b"g", b"new-a")
        send(start + b"one\rtwo" + finish + b"yes\r", b"Renamed 2 files")
        send(b"zyes\r", b"Restored original names")
        send(b"z", b"Source changed")
        expect_names("new-a", "new-b", b"outside")
        send(b"q", b"Previous buffer")
    print("Wdired partial publication, rollback, retry and guarded multi-step undo passed")
