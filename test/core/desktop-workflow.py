# SPDX-License-Identifier: GPL-3.0-or-later
"""Named desktops are layout snapshots. Switching never discards a live buffer."""
import json
from pathlib import Path
from tempfile import TemporaryDirectory
from editor_pty import editor, undo


def command(action, name):
    return b"\x1bxdesktop-" + action.encode() + b"\r" + name.encode() + b"\r"


with TemporaryDirectory(prefix="Rev desktops ") as folder:
    root = Path(folder)
    state = root / "state"
    opts = {"CHEZ_EDITOR_STATE": str(state)}
    named = state / "desktops" / "data"
    automatic = state / "desktop" / "data"
    one, two = root / "one.txt", root / "二.txt"
    two.write_text("report")
    code = command("switch", "Code")
    notes = command("switch", "笔记")
    with editor(one, "abcdefgh", companions=[two], **opts) as (send, check):
        send(b"\x06" + command("save-as", "Code"), b"Desktop saved   Code")
        # A buffer outside this layout is not a dependency of Code.
        assert two.name not in named.read_text()
        send(b"\x1bxdesktop-save\r", b"Desktop saved   1 frames")
        saved = automatic.read_bytes()
        send(b"\x18\x06" + bytes(two) + b"\r\x1b>" + command("save-as", "笔记"),
             "Desktop saved   笔记".encode())
        both = named.read_bytes()
        assert b"abcdefgh" not in both and b"report" not in both
        send(command("save-as", "Code") + b"no\r", b"Cancelled")
        send(command("save-as", "  "), b"Choose a desktop name")
        assert named.read_bytes() == both

    with editor(one, "abcdefgh", **opts) as (send, check):
        send(code, b"Desktop restored")
        send(b"X" + notes, b"Desktop restored")
        assert one.read_text() == "abcdefgh"
        check(b"!", "report!", two)
        send(code, b"Desktop restored")
        check(b"Y", "aYXbcdefgh")
        check(undo, "aXbcdefgh")
        send(command("delete", "Code") + b"no\r", b"Cancelled")
        assert named.read_bytes() == both

        # Change the shared state after confirmation opens. A second
        # editor's write must win over the stale list.
        send(command("delete", "Code"), b"Delete saved desktop")
        named.write_bytes(both + b"\n")
        send(b"yes\r", b"file changed on disk")
        assert named.read_bytes() == both + b"\n"
        send(command("delete", "Code") + b"yes\r", b"Desktop deleted")
        send(b"\x1bxdesktop-read\r", b"Desktop restored")
        assert automatic.read_bytes() == saved

    # Missing files, bad saved layouts and empty lists must leave the
    # current selection and active file usable.
    two.unlink()
    with editor(one, "safe", **opts) as (send, check):
        send(b"\x06" + notes, b"No files available for this desktop")
        check(b"!", "s!afe")
        remaining = named.read_bytes()
        invalid = json.loads(remaining)
        invalid[1][0][1][2][0][2][0][0][0] = 999999  # out-of-range document
        named.write_text(json.dumps(invalid))
        send(b"\x1bxdesktop-switch\r", b"Invalid desktop")
        check(b"@", "s!@afe")
        named.write_bytes(remaining)
        send(command("delete", "笔记") + b"yes\r", b"Desktop deleted")
        send(b"\x1bxdesktop-switch\r", b"No named desktops")
        assert automatic.read_bytes() == saved
