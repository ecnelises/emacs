# SPDX-License-Identifier: GPL-3.0-or-later
"""Run the remote transfer code locally. No network or SSH configuration."""
from pathlib import Path
import stat
from tempfile import TemporaryDirectory
from editor_pty import editor, undo, save, cancel

op = b"\x18\x06"
with TemporaryDirectory(prefix="SSH editor ") as tmp:
    root = Path(tmp).resolve()
    source = root / "local.txt"
    state = root / "state"
    target = root / "测试 $HOME 'name'; echo X.txt"
    target.write_text("α\n")
    target.chmod(0o640)
    ssh = root / "ssh"
    # Execute the fixed program just as the login shell would. Fail if
    # either a document path or its contents leaked into the command.
    ssh.write_text("""#!/bin/sh
set -eu
test "$1" = -T
test "$2" = -oBatchMode=yes
test "$3" = -oStrictHostKeyChecking=yes
test "$4" = -oClearAllForwardings=yes
test "$5" = -oForwardAgent=no
test "$6" = -oConnectTimeout=8
test "$7" = --
test "$8" = me@fixture
test "$#" = 9
case "$9" in *'$HOME'*|*'测试'*|*'α'*) exit 3;; esac
echo ssh >> log
if test -e delayed; then sleep 0.35; fi
if test -e broken; then exit 255; fi
if test -e lose-reply; then
    result=$(/bin/sh -c "$9")
    test "$result" = "CHEZ1 saved"
    sleep 0.25
    exit 255
fi
exec /bin/sh -c "$9"
""")
    ssh.chmod(0o700)
    env = dict(PATH=f"{root}:/usr/bin:/bin", CHEZ_EDITOR_STATE=str(state))
    uri = b"ssh://me@fixture" + str(target).encode() + b"\r"
    with editor(source, "local", **env) as (send, check):
        for address in (b"-oProxyCommand=oops", b"bad host", b"a@b@c", b"user@-alias"):
            send(op + b"ssh://" + address + b"/example\r", b"Invalid SSH target")
        assert not (root / "log").exists()
        send(op + uri, b"Opened SSH file")
        send(b"1" + save, b"Saved SSH file")
        assert target.read_text() == "1α\n"
        assert stat.S_IMODE(target.stat().st_mode) == 0o640
        send(undo + save, b"Saved SSH file")
        assert target.read_text() == "α\n"
        (root / "delayed").touch()
        send(b"A" + save, b"SSH save running")
        send(b"B", b"Saved SSH snapshot. Newer edits pending")
        assert target.read_text() == "Aα\n"
        (root / "delayed").unlink()
        send(save, b"Saved SSH file")
        assert target.read_text() == "ABα\n"
        target.write_text("external")
        send(b"C" + save, b"Remote file changed")
        (root / "broken").touch()
        send(b"\x18pWoffline.txt\r", b"Saved local copy. SSH buffer unchanged")
        assert (root / "offline.txt").read_text() == "ABCα\n"
        (root / "broken").unlink()
        send(b"\x1bxediff-current-file\r", b"Difference 1/1")
        send(b"b", b"Copied B to A")
        send(b"g", b"No differences")
        send(undo, "ABCα".encode())
        send(save, b"Remote file changed")
        send(b"\x15\x18s", b"Save SSH buffers individually")
        assert target.read_text() == "external"
        send(b"\x18\x17rescue.txt\r", b"Saved")
        assert (root / "rescue.txt").read_text() == "ABCα\n"
        linked = root / "link"
        linked.symlink_to(target)
        send(op + b"ssh://me@fixture" + str(linked).encode() + b"\r", b"Remote file refused")
        target.write_bytes(b"\xff")
        send(op + uri, b"Remote file refused")
        (root / "broken").touch()
        send(op + uri, b"SSH failed")
        (root / "broken").unlink()
        (root / "delayed").touch()
        send(op + uri, b"SSH open running")
        send(cancel, b"Cancelled SSH open")
    assert not list(root.glob(".chez-write-*"))
    assert not any(b"ssh://" in p.read_bytes() for p in state.rglob("*") if p.is_file())
    assert source.read_text() == "local"
    target.write_text("中文\n")
    (root / "delayed").unlink()
    with editor(source, "local", initial=uri[:-1].decode(), greeting=b"Opened SSH file", **env) as (send, _):
        send(b"!" + save, b"Saved SSH file")
        assert target.read_text() == "!中文\n"
        target.write_text("changed on server\n")
        send(b"\x18pR", b"Reverted remote buffer")
        send(b"\x01#" + save, b"Saved SSH file")
        assert target.read_text() == "#changed on server\n"
        send(b"\x18\x1b[C", b"*scratch")
    target.write_text("base\n")
    with editor(source, "local", initial=uri[:-1].decode(), greeting=b"Opened SSH file", **env) as (send, _):
        (root / "lose-reply").touch()
        send(b"Q" + save, b"SSH save running")
        send("文".encode(), b"SSH failed during save. C-x p R to verify")
        (root / "lose-reply").unlink()
        assert target.read_text() == "Qbase\n"
        send(b"\x18pR", b"Remote save verified. Newer edits pending")
        assert target.read_text() == "Qbase\n"
        send(save, b"Saved SSH file")
        assert target.read_text() == "Q文base\n"
    print("SSH file editing, mode, stale save, cancellation, local rescue and conflict checks passed")
