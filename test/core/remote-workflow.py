# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise the real ER3 helper with a private local stand-in for ssh."""
import os
from pathlib import Path
import shutil
import stat
import subprocess
import time
import sys
from tempfile import TemporaryDirectory
from editor_pty import editor, undo, redo, save, cancel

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
case "$9" in
  "$EXPECT --workspace") mode=--workspace; echo ssh >> log;;
  "$EXPECT --job") mode=--job; echo job >> log;;
  *) exit 3;;
esac
if test -e delayed; then sleep 1; fi
while test -e hold-save; do sleep 0.05; done
if test "$mode" = --job && test -e old-jobs; then
    echo CAPS 3 jobs git
    IFS= read -r header
    printf 'DATA 10\\n0 0\\nplain\\nEND 0\\n'
    exit 0
fi
if test -e broken; then exit 255; fi
if test -e mismatch; then echo CAPS 2; exit 0; fi
if test -e bad-page; then
    echo CAPS 3 page patch list files find
    IFS= read -r header
    echo ER1 8 1 0 1
    echo xEND 0
    exit 0
fi
exec "$HELPER" "$mode"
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
        if os.getenv("EMACS_CHEZ_REMOTE_BENCH") == "1":
            # Include editor dispatch, nonblocking pipe polling, helper
            # validation and fsync, but no network or remote host latency.
            latency = []
            for keys in ("首".encode(), undo) * 10:
                start = time.perf_counter()
                send(keys + save, b"Saved SSH file")
                latency.append((time.perf_counter() - start) * 1000)
                expected = initial if keys == undo else "首" + initial
                assert target.read_bytes() == expected.encode()
            latency.sort()
            print(f"ER3 local PTY {len(initial.encode())} bytes, {len(latency)} saves, "
                  f"p50 {latency[9]:.2f} ms, p95 {latency[18]:.2f} ms")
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

    trim = b"\x1bxdelete-trailing-whitespace-mode\r"
    target.write_bytes(b"before  \r\nafter \t\n\n")
    with editor(source, "local", **env) as (send, _):
        send(op + url(target), b"Opened native SSH file")
        send(trim + b"!" + save, b"Saved SSH file")
        assert target.read_bytes() == b"!before\r\nafter\n"
        send(undo + trim + save, b"Saved SSH file")
        assert target.read_bytes() == b"!before  \r\nafter \t\n\n"
    target.write_text(initial + "external")

    # TAB starts an async listing in the existing file minibuffer. Keep
    # editing there while waiting, then reuse the pipe to open a candidate.
    remote_dir = url(tree)[:-1] + b"/"
    leaf_dir = url(nested)[:-1] + b"/"
    visits = len((root / "log").read_text().splitlines())
    with editor(source, "local", **env) as (send, _):
        send(op + remote_dir + b"su" + cancel, b"Cancelled")
        assert len((root / "log").read_text().splitlines()) == visits
        send(op + remote_dir + b"su\t", b"leaf.txt")
        send(b"\x7f", "测试 $HOME".encode())
        send(b"sub\t", b"leaf.txt")
        send(b"le\t", b"/sub/leaf.txt")
        send(b"\r", b"Opened native SSH file")
        send(b"!" + save, b"Saved SSH file")
        assert other.read_text() == "!α😀\nfoo ! found\n"
        send(undo + save, b"Saved SSH file")
        send(op, b"TAB for SSH")
        send(b"\t", b"leaf.txt")
        send(b"\x0c", "测试 $HOME".encode())
        send("测试".encode() + b"\t\r", b"Opened native SSH file")
        assert len((root / "log").read_text().splitlines()) == visits + 1
        send(b"\x18d" + remote_dir + b"su\t", b"No subdirectories")
        send(b"\r", b"Remote directory")
        send(b"leaf\r", b"Native SSH buffer")
    with editor(source, "local", **env) as (send, _):
        gate = root / "hold-save"
        gate.touch()
        try:
            send(op + leaf_dir + b"le\t", b"SSH listing")
            send(b"a", b"/sub/lea")
        finally:
            gate.unlink()
        send(b"", b"leaf.txt")
        send(b"\x0e\r", b"Opened native SSH file")
        send(b"\x1bxremote-disconnect\r", b"Disconnected native file and job channels")
        gate.touch()
        try:
            send(op + remote_dir + b"\t", b"SSH listing")
            send(cancel, b"Cancelled")
        finally:
            gate.unlink()
        send(op + remote_dir + b"sub/le\t\r", b"Native SSH buffer")
        send(op + remote_dir + b"invalid/\t", b"Remote file unavailable")
        send(b"\x0c", b"sub/")
        send(b"unmatched", b"No matches")
        send(cancel, b"Cancelled")
    print("Native path TAB, parent, C-g, queued Return, live filtering and directory-only completion passed")

    # No files from the remote host are persisted in local layout or draft state.
    assert not any(b"ssh+native://" in p.read_bytes() for p in state.rglob("*") if p.is_file())
    assert not list(tree.rglob(".emacs-range-*"))
    # Exercise truncated negotiation, failed startup, C-g and reconnect
    # without having to switch buffer or restart the editor.
    override = '(editor-remote-helper! "/opt/editor/bin/emacs-remote")'
    env.update(EXPECT="/opt/editor/bin/emacs-remote")
    with editor(source, "local", override, **env) as (send, _):
        for toggle, reply in [("mismatch", b"Incompatible emacs-remote"), ("broken", b"SSH failed"),
                              ("bad-page", b"Malformed remote response")]:
            (root / toggle).touch()
            send(op + url(other), reply)
            (root / toggle).unlink()
        (root / "delayed").touch()
        send(op + url(other), b"Remote GET running")
        send(cancel, b"Cancelled remote request")
        (root / "delayed").unlink()
        send(b"\x18d" + url(nested), b"Remote directory")
        send(b"leaf\r", b"Opened native SSH file")
        send(b"\x03,R", b"Reloaded Scheme profile")
        # The reload closed the old connection. Hold its replacement at
        # negotiation until the editor has refused the second reload.
        before_save = other.read_bytes()
        gate = root / "hold-save"
        gate.touch()
        try:
            send(b"?" + save, b"Remote save running")
            send(b"\x03,R", b"SSH save pending")
            assert other.read_bytes() == before_save
        finally:
            gate.unlink()
        send(b"", b"Saved SSH file")
        assert other.read_bytes() == b"?" + before_save
        send(b"\x03,R", b"Reloaded Scheme profile")
        send(undo + save, b"Saved SSH file")
        assert other.read_bytes() == before_save
        linked = tree / "link"
        linked.symlink_to(other)
        send(op + url(linked), b"Remote file unavailable")
        invalid = tree / "invalid"
        invalid.write_bytes(b"\xff")
        send(op + url(invalid), b"Remote file must be UTF-8")
        invalid.write_bytes(b"\0")
        send(op + url(invalid), b"Remote file must be UTF-8")
        with invalid.open("wb") as handle:
            handle.truncate(16777217)
        send(op + url(invalid), b"Remote file exceeds 16 MiB")
        invalid.write_bytes(b"")
        send(op + url(invalid), b"Opened native SSH file")
        send(b"!" + save, b"Saved SSH file")
        assert invalid.read_bytes() == b"!"
        send(undo + save, b"Saved SSH file")
        assert invalid.read_bytes() == b""
    print("Native negotiation, cancellation, reconnect, size and type guards passed")

    # A lost write acknowledgement, a genuine conflict, and typing
    # during a reload need three different outcomes.
    review = tree / "conflict.txt"
    review.write_text("before\n")
    revert = b"\x18pR"
    compare = b"\x18p="
    with editor(source, "local", override, initial=url(review)[:-1].decode(),
                greeting=b"Opened native SSH file", **env) as (send, _):
        send(b"\x1bxremote-disconnect\r", b"Disconnected native file and job channels")
        send(compare, b"No differences")
        review.write_text("outside\n")
        send(b"L" + save, b"Remote file changed")
        local_copy = root / "我的副本.txt"
        send(b"\x18pW", b"Save local copy to new file")
        send(bytes(local_copy) + b"\r", b"Saved local copy. SSH buffer unchanged")
        assert local_copy.read_bytes() == b"Lbefore\n"
        assert review.read_bytes() == b"outside\n"
        send(b"\x18pW" + bytes(local_copy) + b"\r", b"Destination exists")
        link = root / "local-link.txt"
        link.symlink_to(local_copy)
        send(b"\x18pW" + bytes(link) + b"\r", b"Refusing a symbolic link")
        assert link.is_symlink() and local_copy.read_bytes() == b"Lbefore\n"
        send(compare, b"Difference 1/1")
        send(b"a", b"SSH snapshot is read-only")
        send(b"wa", b"Quit Ediff to save or verify")
        send(b"b", b"Copied B to A")
        send(b"u", b"Restored original difference")
        send(b"q", b"Ediff closed")
        assert review.read_bytes() == b"outside\n"
        send(revert, b"Replace unsaved edits")
        send(cancel, b"ancelled")
        send(save, b"Remote file changed")
        send(revert, b"Replace unsaved edits")
        send(b"yes\r", b"Reverted remote buffer")
        send(undo, b"Lbefore")
        send(redo, b"outside")
        send(b"\x01N" + save, b"Saved SSH file")
        assert review.read_text() == "Noutside\n"
        review.write_text("latest\n")
        (root / "delayed").touch()
        send(compare, b"Remote GET running")
        send("早".encode(), b"Stale remote read discarded")
        send(compare, b"Remote GET running")
        send(cancel, b"Cancelled remote request")
        send(revert, b"Remote GET running")
        send(b"A", b"Stale remote read discarded")
        send(save, b"Remote file changed")
        send(revert, b"Remote GET running")
        send(cancel, b"Cancelled remote request")
        (root / "delayed").unlink()
        # Simulate a peer that already published this exact snapshot.
        review.write_text("N早Aoutside\n")
        send(b"\x1bxdiff-buffer-with-file\r", b"No differences")
        # Comparing a snapshot does not acknowledge a save, even if the
        # two texts happen to match at this point.
        send(b"\x1b:(document-dirty? (current-document))\r", b"=> #t")
        send(revert, b"Remote contents verified")
        send(b"B" + save, b"Saved SSH file")
        assert review.read_text() == "N早ABoutside\n"
    print("Remote conflict review, undo, cancellation and verification passed")

    # Local isolated repository. No configured hooks, remotes or network.
    work = tree / "repo"
    work.mkdir(mode=0o700)
    sample = work / "sample.cpp"
    sample.write_text("int one;\n")
    git_env = dict(HOME=str(root), GIT_CONFIG_NOSYSTEM="1", PATH="/usr/bin:/bin")
    def git(*args):
        return subprocess.check_output(["git", *args], cwd=work, env=git_env)

    git("init", "-q")
    git("add", "--", "sample.cpp")
    sample.write_text("int two;\n")
    before = git("status", "--porcelain")
    with editor(source, "local", override, initial=url(sample)[:-1].decode(),
                greeting=b"Opened native SSH file", **env) as (send, _):
        send(b"\x18pc", b"Remote compile command")
        send(b"touch refused\r", b"Type yes")
        send(b"no\r", b"Cancelled")
        assert not (work / "refused").exists()
        send(b"\x18pc", b"Remote compile command")
        send(b"test -f sample.cpp && printf 'built bytes'\r", b"Type yes")
        send(b"yes\r", b"Remote BUILD exited 0")
        send(b"\x18pO", b"built bytes")
        send(b"\r", b"built bytes")
        if shutil.which("c++", path=env["PATH"]):
            send(b"\x18pc", b"Remote compile command")
            send(b"c++ -std=c++17 -fsyntax-only sample.cpp\r", b"Type yes")
            send(b"yes\r", b"Remote BUILD exited 0", seconds=12)
        send(b"\x18pt", b"Remote test command")
        send(b"exit 7\r", b"Type yes")
        send(b"yes\r", b"Remote TEST exited 7")
        for key, marker in [(b"", b"AM sample.cpp"), (b"\x0e", b"+int two;"),
                            (b"\x0e\x0e", b"+int one;")]:
            send(b"\x03g", b"Remote Git")
            send(key + b"\r", b"Type yes")
            send(b"yes\r", marker)
            send(cancel, b"Cancelled")
        assert git("status", "--porcelain") == before
        send(b"\x18pt", b"Remote test command")
        send(b"sleep 1\r", b"Type yes")
        send(b"yes\r", b"Remote TEST running")
        send(b"\x18pK", b"Cancelled remote job")
        send(b"x" + save, b"Saved SSH file")
        assert sample.read_text() == "xint two;\n"
    print("Confirmed remote build/test, cancellation and read-only Git passed")

    # Jobs report host timestamps. The workspace channel checks each
    # diagnostic source before the editor can change focus or open a buffer.
    def remote_build(command, kind="compile", code=1):
        send(b"\x18pc" if kind == "compile" else b"\x18pt", f"Remote {kind} command".encode())
        send(command.encode() + b"\r", b"Type yes")
        name = "BUILD" if kind == "compile" else "TEST"
        send(b"yes\r", f"Remote {name} exited {code}".encode(), seconds=12)

    src = work / "src"
    src.mkdir(mode=0o700)
    nested_file = src / "中文 header.hpp"
    nested_text = "α😀\r\nxyzt\r\n"
    nested_file.write_bytes(nested_text.encode())
    sample.write_text("first\nsecond\n")
    (work / "alias").symlink_to(src)
    next_error, previous_error = b"\x18pn", b"\x18pP"
    first = "Remote diagnostic  ./src/中文 header.hpp:2:3:".encode()
    second = f"Remote diagnostic  {sample}:1:2:".encode()
    with editor(source, "local", override, initial=url(sample)[:-1].decode(),
                greeting=b"Opened native SSH file", **env) as (send, _):
        remote_build(r"""printf '../ignored:2:3: skip\n/not-here.cpp:1:1: skip\n\033[31m./src/中文 header.hpp:2:3: error\033[0m\n%s/sample.cpp:1:2: warning\n' "$PWD"; exit 1""")
        send(b"\x1bgp", second)
        send(b"\x18`", first)
        # A nested diagnostic inherits the root of the completed build.
        send(b"\x1bgn", second)
        send(previous_error, first)
        send(b"\x1b,", b"Previous location")
        send(b"\x18pO", b"Remote BUILD exited 1")
        send(b"\r", first)
        if os.getenv("EMACS_CHEZ_REMOTE_BENCH") == "1":
            elapsed = []
            for marker in (second, first) * 10:
                start = time.perf_counter()
                send(next_error, marker)
                elapsed.append((time.perf_counter() - start) * 1000)
            elapsed.sort()
            print(f"ER3 local PTY, {len(elapsed)} cross-file jumps, "
                  f"p50 {elapsed[9]:.2f} ms, p95 {elapsed[18]:.2f} ms")
        send(b"!" + save, b"Saved SSH file")
        assert nested_file.read_bytes() == "α😀\r\nxy!zt\r\n".encode()
        send(previous_error, second)
        send(next_error, b"Remote source or project changed")
        send(next_error, second)
        send(b"x" + previous_error, b"Remote source or project changed")
        send(next_error, b"Remote buffer has unsaved edits")
        send(undo, b"first")
        send(next_error, b"Remote source or project changed")
        send(next_error, second)
        send(b"?" + save, b"Saved SSH file")
        assert sample.read_bytes() == b"f?irst\nsecond\n"

        # Reject out-of-tree paths, intermediate links and nonexistent lines.
        remote_build("echo '../ignored.cpp:1:1: error'; echo /outside.cpp:2:3:; exit 1")
        send(next_error, b"no locations in project")
        remote_build("echo 'alias/中文 header.hpp:2:1: error'; echo sample.cpp:88:3:; exit 1")
        send(next_error, b"Remote file unavailable")
        send(next_error, b"Line outside file")

        # A late callback cannot navigate away after intervening typing.
        remote_build("echo sample.cpp:2:1:; exit 1", "test")
        send(b"\x1bxremote-disconnect\r", b"Disconnected native file and job channels")
        gate = root / "hold-save"
        gate.touch()
        try:
            send(next_error, b"Remote LOCATE running")
            send(b"Z", b"f?Zirst")
        finally:
            gate.unlink()
        send(b"", b"Stale remote diagnostic discarded")
        send(undo, b"f?irst")
        send(next_error, b"Remote diagnostic  sample.cpp:2:1:")

        # Restoring mtime after changing content must still fail the ctime check.
        old = sample.stat()
        sample.write_text("outside\n")
        os.utime(sample, ns=(old.st_atime_ns, old.st_mtime_ns))
        send(next_error, b"Remote source or project changed")
        remote_build("echo sample.cpp:1:1:; exit 1")
        send(next_error, b"Buffer differs from remote file")
        send(revert, b"Reverted remote buffer")
        send(next_error, b"Remote diagnostic  sample.cpp:1:1:")
        # A read-only Git report never becomes a diagnostics source.
        send(b"\x03g", b"Remote Git")
        send(b"\r", b"Type yes")
        send(b"yes\r", b"AM sample.cpp")
        send(cancel, b"Cancelled")
        send(next_error, b"Remote diagnostic  sample.cpp:1:1:")
        send(b"\x18pt", b"Remote test command")
        send(b"sleep 1\r", b"Type yes")
        send(b"yes\r", b"Remote TEST running")
        send(b"\x18pK", b"Cancelled remote job")
        send(next_error, b"No completed remote job output")

        # An older ER3 job channel still offers output without unsafe jumps.
        send(b"\x1bxremote-disconnect\r", b"Disconnected native file and job channels")
        (root / "old-jobs").touch()
        try:
            remote_build("echo plain", code=0)
            send(b"\x18pO", b"plain")
            send(cancel, b"Cancelled")
            send(next_error, b"Update emacs-remote")
        finally:
            (root / "old-jobs").unlink()
    print("Remote next/previous error, output selection, path, revision and stale reply checks passed")

    if shutil.which("c++", path=env["PATH"]):
        problem = src / "problem.cpp"
        clang = shutil.which("clang++", path=env["PATH"])
        comment = "/* 你😀 */ " if clang else ""
        code = "int answer() {\n  " + comment + "return missing;\n}\n"
        problem.write_text(code)
        command = ("clang++" if clang else "c++") + " -std=c++17 -fsyntax-only src/problem.cpp"
        with editor(source, "local", override, initial=url(sample)[:-1].decode(),
                    greeting=b"Opened native SSH file", **env) as (send, _):
            remote_build(command)
            send(next_error, b"Remote diagnostic  src/problem.cpp:2:")
            send(b"\x04" * len("missing") + b"42" + save, b"Saved SSH file")
            assert problem.read_text() == code.replace("missing", "42")
            send(b"\x18pc", f"[{command}]".encode())
            send(b"\r", b"Type yes")
            send(b"yes\r", b"Remote BUILD exited 0", seconds=12)
            send(next_error, b"no locations in project")
        print("Remote compiler diagnostic, fix, save and confirmed rebuild passed")

    # A path can still match after a project has been replaced in place.
    # Both files predate the job, so only directory identity catches this.
    live = tree / "live"
    replacement = tree / "replacement"
    for folder in (live, replacement):
        folder.mkdir(mode=0o700)
        (folder / "same.cc").write_text("identical\n")
    with editor(source, "local", override, initial=url(live / "same.cc")[:-1].decode(),
                greeting=b"Opened native SSH file", **env) as (send, _):
        remote_build("echo same.cc:1:2:; exit 1")
        live.rename(tree / "prior")
        replacement.rename(live)
        send(next_error, b"Remote source or project changed")

    # Simulate loss of the SSH channel under a silent command. The job
    # helper must kill the child process group even with no stdout pending.
    command = b"touch started; sleep 1; touch escaped"
    wd = str(work).encode()
    request = f"ER3 TEST {len(wd)} {len(command)}\n".encode() + wd + command
    with subprocess.Popen([helper, "--job"], stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE) as proc:
        assert proc.stdout.readline() == b"CAPS 3 jobs git locate\n"
        proc.stdin.write(request)
        proc.stdin.flush()
        for _ in range(200):
            if (work / "started").exists():
                break
            time.sleep(0.01)
        assert (work / "started").exists()
        proc.stdin.close()
        assert proc.stdout.readline() == b"END 6\n"
        assert proc.wait(timeout=2) == 0
    result = subprocess.run([helper, "--workspace"], input=request,
                            capture_output=True, timeout=2)
    assert result.returncode == 1
    time.sleep(1.05)
    assert not (work / "escaped").exists()
    print("Remote job cancellation on pipe loss and file/job separation passed")
