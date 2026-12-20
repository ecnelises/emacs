# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise the real ER3 helper with a private local stand-in for ssh."""
import os
from pathlib import Path
import stat
import sys
from tempfile import TemporaryDirectory
from editor_pty import editor, undo, save, cancel

helper = Path(sys.argv[4]).resolve()
op = b"\x18\x06"
with TemporaryDirectory(prefix="Native workspace ") as tmp:
    root = Path(tmp).resolve()
    source = root / "local.txt"
    state = root / "state"
    tree = root / "project"
    tree.mkdir(mode=0o700)
    target = tree / "测试 $HOME 'name'; echo X.txt"
    initial = "x" * 262143 + "😀" + "\n" + ("α\n" * 91000) + "tail\n"
    target.write_bytes(initial.encode())
    target.chmod(0o640)
    nested = tree / "sub"
    nested.mkdir(mode=0o700)
    other = nested / "leaf.txt"
    other.write_text("α😀\nfoo 🎯 found\n")
    ssh = root / "ssh"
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
test "$9" = "$EXPECT --workspace"
echo ssh >> log
if test -e delayed; then sleep 1; fi
if test -e broken; then exit 255; fi
if test -e mismatch; then echo CAPS 2; exit 0; fi
exec "$HELPER" --workspace
""")
    ssh.chmod(0o700)
    env = dict(PATH=f"{root}:/usr/bin:/bin", CHEZ_EDITOR_STATE=str(state),
               HELPER=str(helper), EXPECT="emacs-remote")
    def url(path):
        return b"ssh+native://me@fixture" + str(path).encode() + b"\r"

    with editor(source, "local", **env) as (send, check):
        for address in (b"-oProxyCommand=oops", b"bad host", b"a@b@c", b"user@-alias"):
            send(op + b"ssh+native://" + address + b"/example\r", b"Invalid SSH target")
        assert not (root / "log").exists()
        send(op + url(target), b"Opened native SSH file")
        send("首".encode() + save, b"Saved SSH file")
        assert target.read_bytes() == ("首" + initial).encode()
        assert stat.S_IMODE(target.stat().st_mode) == 0o640
        send(undo + save, b"Saved SSH file")
        assert target.read_bytes() == initial.encode()
        send(b"\x18pf", b"Remote project")
        send(b"leaf\r", b"Opened native SSH file")
        send(b"\x18pg", b"Project literal")
        send("🎯".encode() + b"\r", b"Remote matches")
        send(b"\r", b"Remote match")
        send(b"!" + save, b"Saved SSH file")
        assert other.read_text() == "α😀\nfoo ! found\n", other.read_text()
        send(b"\x18\n", b"Remote directory")
        send(b"../\r", b"Remote LIST running")
        send(b"", b"Remote directory")
        send(b"echo\r", b"Native SSH buffer")
        assert (root / "log").read_text().splitlines() == ["ssh"]
        target.write_text(initial + "external")
        send(b"C" + save, b"Remote file changed")
        assert target.read_text() == initial + "external"
        send(b"\x18\x17rescue.txt\r", b"Saved")
        assert (root / "rescue.txt").read_text() == "C" + initial
    print("Native GET/PATCH, preserved bytes, directory and search passed")
