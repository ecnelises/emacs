# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise live LSP, reviewed workspace edits and typing through a PTY."""
import contextlib
import fcntl
import json
import os
from pathlib import Path
import pty
import select
import shutil
import struct
import subprocess
import sys
import tempfile
import termios
import time


def stub():
    """A deliberately slow server with no access to an interactive terminal."""
    rx, tx = sys.stdin.buffer, sys.stdout.buffer

    def send(obj, pause=False):
        body = json.dumps(dict(jsonrpc="2.0", **obj)).encode()
        header = f"Content-Length: {len(body)}\r\n\r\n".encode()
        tx.write(header[:6])
        if pause:
            tx.flush()
            while not Path("resume").exists():
                time.sleep(0.01)
        tx.write(header[6:] + body)
        tx.flush()

    def loc(n):
        return {"line": 0, "character": n}

    versions = {}
    while line := rx.readline():
        n = int(line.split(b":")[1])
        assert rx.readline() == b"\r\n"
        msg = json.loads(rx.read(n))
        method, args = msg["method"], msg["params"]
        doc = args.get("textDocument", {})
        uri = doc.get("uri")
        if method == "initialize":
            send(dict(id=msg["id"], result={"capabilities": {}}))
        elif method in ("textDocument/didOpen", "textDocument/didChange"):
            versions[uri] = doc["version"]
            if method.endswith("didChange"):
                for v, message in [(doc["version"] - 1, "STALE"), (doc["version"], "Live issue")]:
                    send(dict(method="textDocument/publishDiagnostics",
                              params=dict(uri=uri, version=v, diagnostics=[
                                  dict(message=message, range=dict(start=loc(0), end=loc(1)))])))
        elif method == "textDocument/didClose":
            del versions[uri]
        elif method == "textDocument/completion":
            send(dict(id=msg["id"], result=[dict(label="squared")]), pause=True)
        elif method == "textDocument/hover":
            tx.write(b"Content-Length: 9000000\r\n\r\n")
            tx.flush()
        elif method == "textDocument/rename":
            name = args["newName"]
            edit = dict(newText=name, range=dict(start=loc(0), end=loc(6)))
            current = dict(uri=uri, version=versions[uri])
            other = Path("other.c").resolve().as_uri()
            target = dict(uri=other, version=versions.get(other))
            edits = [edit]
            if name == "stale":
                target["version"] = -1
            if name == "overlap":
                edits.append(edit)
            if name == "escape":
                target = dict(uri=Path("../outside.c").resolve().as_uri())
            if name == "closecheck":
                assert other not in versions
            if name == "extra":
                edits = [dict(edit, newText="unexpected")]
            if name == "renameFile":
                changes = [dict(kind="delete", uri=other)]
            else:
                changes = [dict(textDocument=current, edits=[edit]),
                           dict(textDocument=target, edits=edits)]
            send(dict(id=msg["id"], result=dict(documentChanges=changes)))


if sys.argv[1] == "--stub":
    stub()
    sys.exit(0)

embedded = sys.argv[1] == "--embedded"
command = [Path(sys.argv[2]).resolve(), "-nw"] if embedded else sys.argv[1:]
scheme = (Path(sys.argv[3]) if len(sys.argv) > 3 else Path(__file__).resolve().parents[2] / "scheme"
          ) if embedded else Path(sys.argv[-2]).parent
default = (scheme / "init.scm").read_text()
lsp = b"\x03l"
save_all = b"\x18s"


@contextlib.contextmanager
def editor(*files):
    master, slave = pty.openpty()
    pending = b""

    def send(keys, marker, timeout=5):
        nonlocal pending
        while keys:
            keys = keys[os.write(master, keys):]
        deadline = time.monotonic() + timeout
        while marker not in pending:
            if not select.select([master], [], [], max(0, deadline - time.monotonic()))[0]:
                raise AssertionError((marker, pending[-650:]))
            pending += os.read(master, 65536)
        before, pending = pending.split(marker, 1)
        return before

    try:
        fcntl.ioctl(master, termios.TIOCSWINSZ, struct.pack("HHHH", 15, 130, 0, 0))
        with subprocess.Popen([*command, *files], env=env, stdin=slave,
                              stdout=slave, stderr=slave) as child:
            try:
                send(b"", b"C-x C-s save")
                yield send
                send(b"\x18\x03", b"\x1b[?1049l")
                assert child.wait(timeout=3) == 0
            finally:
                if child.poll() is None:
                    child.kill()
    finally:
        os.close(slave)
        os.close(master)


with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    repo = root / "source 空"
    repo.mkdir()
    env = {k: v for k, v in os.environ.items() if not k.startswith("CHEZ_EDITOR_")}
    env.update(HOME=str(root), XDG_CONFIG_HOME=str(root / "config"),
               XDG_CACHE_HOME=str(root / "cache"), CHEZ_EDITOR_STATE=str(root / "state"))
    profile = root / "test.scm"
    env["CHEZ_EDITOR_PROFILE"] = str(profile)
    profile.write_text(default + "\n(editor-server! 'c \"python3\" "
                       + json.dumps(str(Path(__file__).resolve()), ensure_ascii=False)
                       + ' "--stub")\n')
    outside = root / "outside.c"
    current, other = repo / "file.c", repo / "other.c"
    for source in (outside, current, other):
        source.write_text("square")
    with editor(current, other, outside) as send:
        send(lsp + b"s", b"ready  2 documents")
        send(lsp + b"n", b"Checking diagnostics")
        # Waiting for a diagnostic and a partial completion header must
        # both leave the terminal responsive. No response until 'resume'.
        send(b"\x05" + lsp + b"/", b"Requesting completion", 2)
        send(b"Z\x18\x13", b"Saved", 2)
        assert current.read_text() == "squareZ"
        send(b"", b"Stale language result discarded", 2)
        (repo / "resume").touch()
        send(lsp + b"n", b"Live issue")
        send(b"\x1f" + lsp + b"n", b"Live issue")
        send(b"\x05" + lsp + b"/", b"Completed")
        send(b"\x1f\x18\x13", b"Saved")
        assert current.read_text() == "square"
        send(lsp + b"h", b"Invalid response size")
        send(lsp + b"r", b"ready  2 documents")
        for name, expected in [(b"escape", b"local source"), (b"stale", b"stale server version"),
                               (b"overlap", b"overlapping"), (b"extra", b"unexpected edits"),
                               (b"renameFile", b"File operations")]:
            send(lsp + b"R" + name + b"\r", expected)
        send(lsp + b"Rcorrect\r", b"Review rename")
        send(b"\r", b"Rename cancelled")
        send(save_all, b"Saved 0 buffers")
        send(b"\x18b\x18k", b"Buffer closed")
        send(b"\x18b" + lsp + b"Rclosecheck\r", b"Apply 2 edits in 2 files")
        other.write_text("square + external")
        send(b"\x0e\r", b"changed on disk")
        send(save_all, b"Saved 0 buffers")
        assert other.read_text() == "square + external"
        other.write_text("square")
        send(lsp + b"Rclosecheck\r", b"Apply 2 edits in 2 files")
        send(b"\x0e\r", b"Renamed")
        assert other.read_text() == "square"
        send(b"\x1f" + save_all, b"Saved 0 buffers")
        send(b"\x18r" + save_all, b"Saved 2 buffers")
        assert current.read_text() == other.read_text() == "closecheck"
        assert outside.read_text() == "square"
    print("Nonblocking LSP, stale replies, malformed frames, review and grouped undo passed")

    if shutil.which("clangd"):
        # Test indexing only inside this disposable project. The ordinary
        # profile deliberately leaves background indexing disabled.
        profile.write_text(default + '\n(editor-server! \'c "clangd" "--background-index=true" '
                           '"--clang-tidy=false" "--enable-config=false" "--log=error")\n')
        main, header = repo / "main.c", repo / "lib.h"
        main.write_text('#include "lib.h"\nint main() { /*😀*/ return square(3); }\n')
        header.write_text("int square(int);\n")
        (repo / "compile_commands.json").write_text(json.dumps([
            dict(directory=str(repo), arguments=["clang", "-c", "main.c"], file="main.c")]))
        with editor(main, header) as send:
            send(lsp + b"s", b"clangd ready  2 documents")
            send(lsp + b"n", b"No server diagnostics")
            send(b"\x18b" + lsp + b"n", b"No server diagnostics")
            send(b"BAD" + lsp + b"n", b"Unknown type name")
            send(b"\x1f" + lsp + b"n", b"No server diagnostics")
            send(b"\x18b\x13square\r\x07\x02", b"Match 1/1")
            # Index publication may lag the first diagnostics.
            for _ in range(15):
                rows = send(lsp + b"Rsquared\r", b"Review rename")
                if b"Apply 2 edits in 2 files" in rows:
                    break
                send(b"\r", b"Rename cancelled")
                time.sleep(0.1)
            else:
                raise AssertionError(rows)
            send(b"\x0e\r", b"Renamed  2 edits in 2 files")
            send(b"\x1f" + save_all, b"Saved 0 buffers")
            send(b"\x18r" + save_all, b"Saved 2 buffers")
            assert "squared(3)" in main.read_text() and "squared(int)" in header.read_text()
        print("clangd multi-document diagnostics and UTF-16 cross-file rename passed")

    # Local idle completion requires neither an LSP process nor a disk
    # search. Cycle from a local name to an unsaved sibling definition.
    source, sibling = repo / "work.scm", repo / "definitions.scm"
    source.write_text("(define alpha-中文 1) (define alpha-next 2)\n")
    sibling.write_text("")
    profile.write_text(default + "\n(automatic-completion! #t)\n")
    with editor(source, sibling) as send:
        send(b"\x18b(define alpha-sibling 3)\x18balph", "alpha-中文  1/3".encode())
        send(b"\x1b[Z", b"alpha-next  2/3")
        send(b"\x1b[Z", b"alpha-sibling  3/3")
        send(b"\t" + save_all, b"Saved 2 buffers")
        assert source.read_text().startswith("alpha-sibling(")
        send(b"\x1f" + save_all, b"Saved 1 buffer")
        assert source.read_text().startswith("alph(")
        send(b"a", "alpha-中文  1/3".encode())
        send(b"\x07" + save_all, b"Saved 1 buffer")
        assert source.read_text().startswith("alpha(")
    source.write_text("(define alpha-next 2)\n")
    profile.write_text(default + "\n(automatic-completion! #f)\n")
    with editor(source) as send:
        send(b"alph", b"alph")
        time.sleep(0.4)
        rows = send(b"\t" + save_all, b"Saved 1 buffer")
        assert b"alpha-next  Tab" not in rows and "alpha-next(" not in source.read_text()
    print("Bounded idle completion, cycling, live siblings, undo and opt-out passed")
