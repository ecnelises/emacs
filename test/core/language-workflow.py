# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise live LSP, reviewed workspace edits and typing through a PTY."""
import contextlib
import fcntl
import json
import os
from pathlib import Path
import pty
import select
import shlex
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
    racket = sys.argv[2:] == ["-l", "racket-langserver"]
    language = "racket" if racket else "c"
    if len(sys.argv) > 2:
        assert racket or sys.argv[2:] == ["updated"]
    key = f"{Path.cwd().name}/{language}"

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
            if Path("record").exists():
                assert args["rootUri"].lower() == Path.cwd().as_uri().lower()
                with Path(f"{language}.pids").open("a") as log:
                    print(os.getpid(), file=log)
            send(dict(id=msg["id"], result={"capabilities": {}}))
        elif method in ("textDocument/didOpen", "textDocument/didChange"):
            if Path("record").exists():
                assert uri.lower().startswith(Path.cwd().as_uri().lower() + "/")
                if method.endswith("didOpen"):
                    if Path("languages").exists():
                        assert uri not in versions
                        with Path("languages").open("a") as log:
                            print(doc["languageId"], file=log)
                    else:
                        assert language == doc["languageId"]
                    assert uri.endswith(".rkt" if racket else ".c")
                    if racket:
                        send(dict(method="textDocument/publishDiagnostics",
                                  params=dict(uri=uri, version=doc["version"], diagnostics=[])))
            versions[uri] = doc["version"]
            if method.endswith("didChange"):
                for v, message in [(doc["version"] - 1, "STALE"), (doc["version"], "Live issue")]:
                    send(dict(method="textDocument/publishDiagnostics",
                              params=dict(uri=uri, version=v, diagnostics=[
                                  dict(message=message, range=dict(start=loc(0), end=loc(1)))])))
        elif method == "textDocument/didClose":
            del versions[uri]
            if Path("record").exists():
                Path(f"{language}.closed").touch()
        elif method == "$/cancelRequest" and Path("record").exists():
            Path(f"{language}.cancelled").touch()
        elif method == "textDocument/completion":
            send(dict(id=msg["id"], result=[dict(label="squared")]), pause=not racket)
        elif method == "textDocument/hover":
            if Path("record").exists() and not Path("broken").exists():
                assert uri in versions
                value = f"{key} {os.getpid()}"
                send(dict(id=msg["id"], result=dict(contents=dict(kind="plaintext", value=value))))
            else:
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
save_all = b"\x15\x18s"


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


def assert_reaped(pid, timeout=1):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return
        time.sleep(0.05)
    raise AssertionError(f"language server {pid} was not reaped")


def newest(directory, lang="c"):
    return int((directory / (lang + ".pids")).read_text().splitlines()[-1])


with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    repo = root / "source 空"
    repo.mkdir()
    env = {k: v for k, v in os.environ.items() if not k.startswith("CHEZ_EDITOR_")}
    env.update(HOME=str(root), XDG_CONFIG_HOME=str(root / "config"),
               XDG_CACHE_HOME=str(root / "cache"), CHEZ_EDITOR_STATE=str(root / "state"))
    profile = root / "test.scm"
    env["CHEZ_EDITOR_PROFILE"] = str(profile)
    stub_path = json.dumps(str(Path(__file__).resolve()), ensure_ascii=False)
    profile.write_text(default + f"\n(editor-server! 'c \"python3\" {stub_path} \"--stub\")\n")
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
        other.write_text("square + external")
        send(lsp + b"Rcorrect\r", b"changed on disk")
        send(save_all, b"Saved 0 buffers")
        assert other.read_text() == "square + external"
        other.write_text("square")
        send(b"\x18\x1b[C\x18k", b"Buffer closed")
        # Closing other.c returns directly to the last visited file.c.
        send(lsp + b"Rclosecheck\r", b"Apply 2 edits in 2 files")
        other.write_text("square + external")
        send(b"\x0e\r", b"changed on disk")
        send(save_all, b"Saved 0 buffers")
        assert other.read_text() == "square + external"
        other.write_text("square")
        send(lsp + b"Rclosecheck\r", b"Apply 2 edits in 2 files")
        send(b"\x0e\r", b"Renamed")
        assert other.read_text() == "square"
        send(b"\x1f" + save_all, b"Saved 0 buffers")
        send(b"\x1b\x1f" + save_all, b"Saved 2 buffers")
        assert current.read_text() == other.read_text() == "closecheck"
        assert outside.read_text() == "square"
    print("Nonblocking LSP, stale replies, malformed frames, review and grouped undo passed")

    # Two servers with identical argv but separate project roots and a
    # separate Racket server in the first root. The fake Racket executable
    # checks the exact command line used by the default profile.
    first, second = root / "first", root / "second"
    for project in (first, second):
        project.mkdir()
        (project / ".chez-project").touch()
        (project / "record").touch()
        (project / "main.c").write_text("square")
    racket = root / "runtime dir" / "racket"
    racket.parent.mkdir()
    racket.write_text("#!/bin/sh\nexec python3 " + shlex.quote(str(Path(__file__).resolve()))
                      + ' --stub "$@"\n')
    racket.chmod(0o700)
    program = first / "main.rkt"
    program.write_text("#lang racket\nsquare")
    original_path = env["PATH"]
    env["PATH"] = str(racket.parent) + os.pathsep + original_path
    cycle = b"\x18\x1b[C"
    connect = lsp + b"s"
    hover = lsp + b"h"
    ready = b"ready  1 documents"
    # A C server must not resolve an optional server for another
    # project. Install it only after that first connection is ready.
    earlier = profile.read_text()
    profile.write_text(earlier + """
(editor-server-alternatives! 'racket '("rev-late-racket" "-l" "racket-langserver"))
""")
    with editor(second / "main.c", program) as send:
        send(connect, ready)
        (racket.parent / "rev-late-racket").symlink_to(racket)
        send(cycle + connect, b"rev-late-racket ready")
        send(hover, f"first/racket {newest(first, 'racket')}".encode())
    profile.write_text(earlier)

    with editor(first / "main.c", second / "main.c", program) as send:
        send(connect, ready)
        a = newest(first)
        send(b"\x05" + lsp + b"/", b"Requesting completion")
        send(cycle + connect, ready)
        b = newest(second)
        send(hover, f"second/c {b}".encode())
        send(cycle + connect, ready)
        r = newest(first, "racket")
        send(lsp + b"n", b"No server diagnostics")
        # The first project's partial frame completes while another
        # language has focus. A late completion must never edit it.
        (first / "resume").touch()
        send(b"", b"Stale language result discarded")
        send(save_all, b"Saved 0 buffers")
        send(hover, f"first/racket {r}".encode())
        send(b"\x0e\x05" + lsp + b"/", b"Completed")
        send(b"\x1f" + cycle + hover, f"first/c {a}".encode())
        send(lsp + b"n", b"Checking diagnostics")
        send(b"\x07" + hover, f"first/c {a}".encode())
        # A diagnostics wait is local, so there is no request ID to cancel.
        assert not (first / "c.cancelled").exists()
        (first / "resume").unlink()
        send(lsp + b"/", b"Requesting completion")
        send(b"\x07" + cycle + hover, f"second/c {b}".encode())
        (first / "resume").touch()
        send(cycle * 2 + hover, f"first/c {a}".encode())
        assert (first / "c.cancelled").exists()
        send(save_all, b"Saved 0 buffers")
        send(cycle + lsp + b"r", ready)
        assert_reaped(b)
        b = newest(second)
        send(cycle + hover, f"first/racket {r}".encode())
        (first / "broken").touch()
        send(cycle + hover, b"Invalid response size")
        assert_reaped(a)
        (first / "broken").unlink()
        send(cycle + hover, f"second/c {b}".encode())
        send(lsp + b"k", b"Language server stopped")
        assert_reaped(b)
        send(hover, b"Use C-c l s")
        send(cycle + hover, f"first/racket {r}".encode())
        send(cycle + connect, ready)
        a = newest(first)
        profile.write_text(profile.read_text().replace('"--stub"', '"--stub" "updated"'))
        send(b"\x03,R", b"Reloaded Scheme profile")
        assert_reaped(a)
        assert_reaped(r)
        send(hover, b"Use C-c l s")
        send(connect, ready)
        a = newest(first)
        send(hover, f"first/c {a}".encode())
    assert_reaped(a)
    env["PATH"] = original_path
    print("Project/argv isolation, Racket adapter, late completion, restart and reload passed")

    # A mode change can keep the same path, document stamp and server.
    # The server must still see a close/open pair with a new language ID.
    config = profile.read_text()
    aliases = [f"(editor-server! '{mode} \"python3\" {stub_path} \"--stub\" \"updated\")\n"
               for mode in ("cpp", "objc", "objcpp")]
    profile.write_text(config + "".join(aliases))
    languages = first / "languages"
    languages.touch()
    with editor(first / "main.c") as send:
        send(connect, ready)
        pid = newest(first)
        for mode_command in ("c++-mode", "objc-mode", "objc++-mode", "normal-mode"):
            send(b"\x1bx" + mode_command.encode() + b"\r" + hover, f"first/c {pid}".encode())
        assert languages.read_text().splitlines() == ["c", "cpp", "objective-c", "objective-cpp", "c"]
        send(save_all, b"Saved 0 buffers")
    assert_reaped(pid)
    profile.write_text(config)
    print("Mode changes reopen unchanged files in the same language server")

    # Opening a ninth project cannot evict an active connection. Closing
    # its last source removes a session after an idle grace period.
    projects = [root / f"p{i}" for i in range(9)]
    for project in projects:
        project.mkdir()
        (project / "record").touch()
        (project / "main.c").write_text("square")
    with editor(*(p / "main.c" for p in projects)) as send:
        for i in range(8):
            send((cycle if i else b"") + connect, ready)
        send(cycle + connect, b"Eight servers running")
        pid = newest(projects[0])
        send(cycle + hover, f"p0/c {pid}".encode())
        send(b"\x18k", b"Buffer closed")
        assert_reaped(pid, timeout=8)
        assert (projects[0] / "c.closed").exists()
        send(connect, ready)  # The last visited buffer was p8.
        send(hover, f"p8/c {newest(projects[8])}".encode())
    for project in projects[1:]:
        assert_reaped(newest(project))
    print("Server limit, idle reclamation and exit cleanup passed")

    if shutil.which("clangd"):
        cpp = root / "cpp"
        cpp.mkdir()
        (cpp / ".chez-project").touch()
        unit = cpp / "main.cpp"
        unit.write_text("constexpr int square(int x) { return x * x; }\n"
                        "int main() { /*😀*/ return square(6) == 36 ? 0 : 1; }\n")
        profile.write_text(default)
        with editor(unit) as send:
            send(lsp + b"s", b"clangd ready")
            send(lsp + b"n", b"No server diagnostics")
            send(b"\x0e\x01\x13square\r\x02" + lsp + b".", b"Server definition")
            send(b"\x1b,\x07" + lsp + b"u", b"References")
            send(b":2:\r", b"Server reference")
            original = unit.read_bytes()
            for apply in (False, True):
                review = send(lsp + b"Rsquared\r", b"Review rename")
                assert b"Apply 2 edits in 1 file" in review and b"main.cpp:2:28" in review, review
                if apply:
                    send(b"\x0e\r", b"Renamed  2 edits in 1 file")
                    assert unit.read_bytes() == original
                    send(b"\x18\x13", b"Saved")
                    assert unit.read_bytes() == original.replace(b"square", b"squared")
                    send(b"\x1f\x18\x13", b"Saved")
                    assert unit.read_bytes() == original
                else:
                    send(b"\r", b"Rename cancelled")
                    send(save_all, b"Saved 0 buffers")
            send(b"\x01BAD" + lsp + b"n", b"Unknown type name")
            send(b"\x1f" + lsp + b"n", b"No server diagnostics")
            send(lsp + b"k", b"Language server stopped")
            send(b"\x1b<\x01// C++\r\x18\x13", b"Saved")
            assert unit.read_text().startswith("// C++\nconstexpr")
            if shutil.which("clang++"):
                send(b"\x18pcclang++ -std=c++20 -fsyntax-only main.cpp\r", b"compile exited 0", 12)
        print("C++ clangd definition, references, reviewed rename, undo, diagnostics and build passed")

        # Force the server path. A local identifier scan must not hide a
        # rejected real-world completion item or a UTF-16 offset mistake.
        member = cpp / "field.cpp"
        raw = ("struct Account { int uniqueBalance; };\n"
               "int balance(Account a) { /*😀*/ return a.uniqueB; }\n")
        member.write_text(raw)
        with editor(member) as send:
            send(lsp + b"s", b"clangd ready  1 documents")
            send(b"\x0e\x01\x13uniqueB\r" + lsp + b"/", b"Completed", 12)
            send(lsp + b"n", b"No server diagnostics")
            send(b"\x18\x13", b"Saved")
            assert member.read_text() == raw.replace("a.uniqueB;", "a.uniqueBalance;")
            send(b"\x1f\x18\x13", b"Saved")
            assert member.read_text() == raw
        print("clangd member completion after a non-BMP character and single undo passed")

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
            send(b"\x18\x1b[C" + lsp + b"n", b"No server diagnostics")
            send(b"BAD" + lsp + b"n", b"Unknown type name")
            send(b"\x1f" + lsp + b"n", b"No server diagnostics")
            send(b"\x18\x1b[C\x13square\r\x07\x02", b"Match 1/1")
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
            send(b"\x1b\x1f" + save_all, b"Saved 2 buffers")
            assert "squared(3)" in main.read_text() and "squared(int)" in header.read_text()
        print("clangd multi-document diagnostics and UTF-16 cross-file rename passed")

    # Local idle completion requires neither an LSP process nor a disk
    # search. Cycle from a local name to an unsaved sibling definition.
    source, sibling = repo / "work.scm", repo / "definitions.scm"
    source.write_text("(define alpha-中文 1) (define alpha-next 2)\n")
    sibling.write_text("")
    profile.write_text(default + "\n(automatic-completion! #t)\n")
    with editor(source, sibling) as send:
        send(b"\x18\x1b[C(define alpha-sibling 3)\x18\x1b[Calph", "alpha-中文  1/3".encode())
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
