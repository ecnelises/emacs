# SPDX-License-Identifier: GPL-3.0-or-later
"""A private OpenSSH stand-in runs the actual PTY, helper and language server."""
from pathlib import Path
import shutil
import sys
from tempfile import TemporaryDirectory

from editor_pty import editor, undo, save

helper = Path(sys.argv[4]).resolve()
with TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    project = root / "项目's $HOME; echo no"
    project.mkdir(mode=0o700)
    (project / "answer.hpp").write_text("constexpr int answer = 42;\n")
    main = project / "main.cpp"
    original = '#include "answer.hpp"\nint main(){ return answer; }\n'
    main.write_text(original)
    ssh = root / "ssh"
    ssh.write_text("""#!/bin/sh
set -eu
case "$1" in
    -tt) test "$2" = -e; test "$3" = none; shift 2;;
    -T) ;;
    *) exit 8;;
esac
test "$2" = -oBatchMode=yes
test "$3" = -oStrictHostKeyChecking=yes
test "$4" = -oClearAllForwardings=yes
test "$5" = -oForwardAgent=no
test "$6" = -oConnectTimeout=8
test "$7" = --
test "$8" = dev@fixture
test "$#" = 9
case "$9" in
  'emacs-remote --workspace') exec "$HELPER" --workspace;;
  'unset CDPATH; cd '*) exec /bin/sh -c "$9";;
  *) exit 9;;
esac
""")
    ssh.chmod(0o700)
    env = dict(PATH=f"{root}:/usr/bin:/bin", HELPER=str(helper), SHELL="/bin/sh")
    lsp = b"\x03l"
    with editor(root / "local.cpp", "int local;\n", **env) as (send, check):
        send(b"\x18\x06ssh+native://dev@fixture" + str(main).encode() + b"\r", b"Opened native SSH file")
        send(b"\x18ps", b"Terminal   C-] editor")
        send(b"echo $$ > session; printf 'SSH-%s\\n' connected\r", b"SSH-connected")
        assert (project / "session").read_text().strip().isdigit()
        send(b"\x1d", b"Terminal hidden")
        send(b"\x03e", b"Terminal   C-] editor")
        send(b'test "$$" = "$(cat session)" && echo session-""resumed\r', b"session-resumed")
        send(b"exit\r", b"Shell exited")
        print("Remote workspace shell, literal directory and resume passed")
        if shutil.which("clangd", path=env["PATH"]):
            send(lsp + b"s", b"clangd ready  1 documents")
            send(lsp + b"n", b"No server diagnostics")
            # The diagnostic should be painted without requesting a popup.
            send(b"\x0e\x01BAD item; ", b"\x1b[4m")
            send(lsp + b"n", b"Unknown type name")
            send(undo + lsp + b"n", b"No server diagnostics")
            send(b"\x01\x13answer\r\x02" + lsp + b".", b"Remote definition")
            send(lsp + b"k", b"Language server stopped")
            send(b"\x01// " + save, b"Saved SSH file")
            assert (project / "answer.hpp").read_text() == "// constexpr int answer = 42;\n"
            assert main.read_text() == original
            print("Remote clangd isolation, inline diagnostics, undo and cross-file definition passed")
