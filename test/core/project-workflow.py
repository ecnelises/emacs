# SPDX-License-Identifier: GPL-3.0-or-later
"""Project commands across two roots, live buffers and an ignored Git path."""
from pathlib import Path
from tempfile import TemporaryDirectory
import os
import shutil
import subprocess
import time

from editor_pty import editor, save, undo, cancel

project = b"\x18p"
find, switch, save_all = b"\x18\x06", b"\x18b", b"\x15\x18s"


def mx(command):
    return b"\x1bx" + command.encode() + b"\r"


with TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    first, second = root / "one", root / "two"
    sub = first / "src"
    sub.mkdir(parents=True)
    second.mkdir()
    (first / ".chez-project").touch()
    (second / "pyproject.toml").write_text("")
    file = sub / "main.txt"
    lib = first / "lib.txt"
    other = second / "other.txt"
    other.write_text("second project")
    lib.write_text("beta42\n")
    with editor(file, "你好😀alpha12\n") as (send, check):
        send(mx("project-root"), bytes(first))
        send(b"\x1b:(project-root (project-current))\r", b'=> "' + bytes(first) + b'"')
        send(b"\x1b:(default-directory)\r", b'=> "' + bytes(sub) + b'"')
        send(b"\x1b:(list (project-name) (map path-last (project-files)) (project-buffers))\r",
             b'=> ("one" ("lib.txt" "main.txt") ("main.txt"))')
        send(b"\x1b:(member (project-root) (project-known-project-roots))\r",
             b'=> ("' + bytes(first) + b'"')
        # C-x p o applies to Scheme extensions and their child processes too.
        send(project + b"oeval-expression\r(default-directory)\r", b'=> "' + bytes(first) + b'"')
        send(project + b"""oeval-expression\r(run-process! '("pwd") "" (lambda (s) (string-append "Child at " s)))\r""",
             b"Child at " + bytes(first))
        send(b"\x1b:(default-directory)\r", b'=> "' + bytes(sub) + b'"')
        cwd = b"!printf '[%s]' \"$PWD\"\r"
        send(project + cwd, b"Shell output  [" + bytes(first) + b"]")
        send(b"\x1b" + cwd, b"Shell output  [" + bytes(sub) + b"]")
        send(project + b"!printf 'line one\\nline two\\n'\r", b"*Shell Command Output*")
        send(b"", b"line two")
        send(b"q", b"Cancelled")
        send(b"\x15" + project + b"!printf hello\r", b"Inserted 5 characters")
        check(b"", "hello你好😀alpha12\n")
        check(undo, "你好😀alpha12\n")
        send(project + b"&printf background\r", b"shell exited 0")
        send(project + b"O", b"background")
        send(cancel, b"Cancelled")
        send(project + b"D", b"Dired   " + bytes(first))
        send(b"q", b"Previous buffer")
        send(project + b"dsrc\r", b"Dired   ~")
        # Dired listings are ordinary buffers. Close both before counting.
        send(b"\x18k", b"main.txt")
        send(b"\x18bone\r\x18k", b"main.txt")
        send(project + b"olook", b"Filter: look")
        send(cancel, b"Cancelled")
        send(project + b"ofind-file\r", b"Find file: " + bytes(first) + b"/")
        send(cancel, b"Cancelled")
        send(project + b"g[broken\r", b"Invalid project regular expression")
        send(project + rb"galpha[0-9]+" + b"\r", b"regexp  1")
        check(b"hit", "你好😀hit\n")
        check(undo, "你好😀alpha12\n")
        # The next search must see the edit that hasn't reached disk yet.
        send(cancel + b"\x1b>temp99" + project + b"gtemp[0-9]+\r", b"regexp  1")
        check(b"", "你好😀alpha12\ntemp99")
        send(project + rb"r([a-z]+)([0-9]+)" + b"\r" + rb"\2-\1" + b"\r", b"Replace? y n ! q")
        send(cancel, b"Cancelled")
        send(project + rb"r\([a-z]+\)\([0-9]+\)" + b"\r" + rb"\2-\1" + b"\r!", b"Replaced 3 in 2 files")
        assert lib.read_text() == "beta42\n"
        send(save_all, b"Saved 2 buffers")
        assert lib.read_text() == "42-beta\n" and file.read_text() == "你好😀12-alpha\n99-temp"
        send(undo + save_all, b"Saved 2 buffers")
        assert lib.read_text() == "beta42\n" and file.read_text() == "你好😀alpha12\ntemp99"
        send(project + b"fli\r", b"Opened lib.txt")
        send(project + b"bmain\r", b"1/2")
        send(project + b"\x02", b"*Project Buffers*")
        send(b"\r", b"2/2")
        send(find + bytes(other) + b"\r", b"3/3")
        send(project + b"pone\rfmain\r", b"Opened main.txt")
        send(project + b"p", b"Switch project")
        send(b"two\rbother\r", b"3/3")
        send(switch + b"lib.txt\r", b"2/3")
        send(b"unsaved" + project + b"k", b"Discard changes in 1")
        send(b"no\r", b"Cancelled")
        send(project + b"kyes\r", b"Closed 2 project buffers")
        check(b"!", "!second project", other)
        assert lib.read_text() == "beta42\n"
    state = root / "state"
    with editor(file, "one", CHEZ_EDITOR_STATE=str(state)) as (send, check):
        send(mx("project-remember-project"), b"Remembered " + bytes(first))
    with editor(other, "two", CHEZ_EDITOR_STATE=str(state)) as (send, check):
        send(project + b"pone\rfmain\r", b"Opened main.txt")
        send(mx("project-forget-project") + b"one\r", b"Forgot " + bytes(first))
    with editor(other, "two", CHEZ_EDITOR_STATE=str(state)) as (send, check):
        send(project + b"pone", b"Switch project 0/0")
        send(cancel, b"Cancelled")
        assert file.exists()
    (first / "run").write_text("#!/usr/bin/env python3\ndef run_task():\n  pass\n")
    with editor(file, "one") as (send, check):
        send(project + b"i", b"index  1")
        send(mx("syntax-info"), b"Scheme python")
        config = first / ".github" / "workflows"
        config.mkdir(parents=True)
        (config / "ci.yml").write_text("name: example\n")
        send(project + b"f./.github/workflows/ci.yml\r", b"Opened ci.yml")
        (first / "README.md").write_text("# Header\n**bold** _emphasis_\n")
        painted = send(project + b"fREADME.md\r", b"Opened README.md")
        assert b"\x1b[1m**bold**" in painted and b"\x1b[3m_emphasis_" in painted
        # Resuming through any buffer picker must keep the PTY, including
        # when the document underneath belongs to a different project.
        terminal = b"Terminal   C-] editor"
        send(b"\x03t", terminal)
        send(b"v=kept; printf 'pty-%s\\n' ready\r", b"pty-ready")
        send(b"\x1d", b"Terminal hidden")
        send(project + b"b*terminal\r", terminal)
        send(b"\x1d", b"Terminal hidden")
        send(project + b"\x02", b"*terminal: one*")
        send(b"\x1b[F\r", terminal)
        send(b"\x1d", b"Terminal hidden")
        send(find + bytes(other) + b"\r", b"Opened file")
        send(switch + b"*terminal\r", terminal)
        send(b'printf "resumed-%s\\n" "$v"\r', b"resumed-kept")
        send(b"\x1d", b"Terminal hidden")
        send(b"\x03wl", b"*terminal: one*")
        send(b"\x0e\r", terminal)
        send(b"\x1d", b"Terminal hidden")
        send(b"\x18\x02", b"*terminal: one*")
        send(b"%terminal\r\r", terminal)
        send(b"\x1d", b"Terminal hidden")
        send(b"\x03b*terminal\r", terminal)
        send(b"exit\r", b"Shell exited")
        send(b"\x18\x02%terminal\r", b"No matching buffers")
        send(b"q", b"other.txt")
        check(b"", "two", other)
    if shutil.which("git"):
        subprocess.run(["git", "init", "-q", first], check=True,
                       env=dict(os.environ, HOME=str(root), GIT_CONFIG_NOSYSTEM="1"))
        (first / ".gitignore").write_text("*.skip\nbuild/\n")
        (first / "keep.skip").write_text("tracked")
        (first / "omit.skip").write_text("ignored")
        (first / ".hidden").write_text("dotfile")
        # A tracked directory replaced with a link must not expose
        # equally named files from outside the project.
        renamed = first / "renamed"
        renamed.mkdir()
        (renamed / "other.txt").write_text("old file")
        subprocess.run(["git", "-C", first, "add", "renamed"], check=True,
                       env=dict(os.environ, HOME=str(root), GIT_CONFIG_NOSYSTEM="1"))
        (renamed / "other.txt").unlink()
        renamed.rmdir()
        renamed.symlink_to(second, target_is_directory=True)
        subprocess.run(["git", "-C", first, "add", "-f", "keep.skip"], check=True,
                       env=dict(os.environ, HOME=str(root), GIT_CONFIG_NOSYSTEM="1"))
        with editor(file, "text") as (send, check):
            send(project + b"frenamed/other", b"Files 0/0")
            send(cancel + project + b"fci.yml\r", b"Opened ci.yml")
            send(switch + b"main.txt\r", b"main.txt")
            send(project + b"fomit", b"Files 0/0")
            send(cancel + project + b"fkeep\r", b"Opened keep.skip")
            send(project + b"f.hidden\r", b"Opened .hidden")
            send(find + bytes(first / "omit.skip") + b"\r", b"omit.skip")
            send(b'\x1b:(member "omit.skip" (map path-last (project-files)))\r', b"=> #f")
            send(project + b"fomit", b"Files 0/0")
            send(cancel + project + b"gignored\r", b"regexp  0")
            send(project + b"rignored\rbad\r", b"Replaced 0 in 0 files")
        # Cancel a live, silent Git child before the five-second timeout.
        # The next request should still see Git's ignore rules and all of
        # the UTF-8 input typed before the first candidate list appears.
        tools = root / "tools"
        tools.mkdir()
        probe = tools / "started"
        git = tools / "git"
        git.write_text('#!/bin/sh\nif [ -f "$PROBE" ]; then exec "$REAL_GIT" "$@"; fi\n'
                       'echo $$ > "$PROBE"\nexec /bin/sleep 10\n')
        git.chmod(0o755)
        target = first / "你好.cpp"
        target.write_text("unicode")
        with editor(file, "text", PATH=str(tools), REAL_GIT=shutil.which("git"),
                    PROBE=str(probe)) as (send, check):
            send(project + b"f" + "预".encode(), b"Reading project files")
            end = time.monotonic() + 2
            while not (probe.exists() and probe.stat().st_size) and time.monotonic() < end:
                time.sleep(.01)
            pid = int(probe.read_text())
            send("输入".encode() + cancel, b"Cancelled", 1.5)
            send(project + b"fomit", b"Files 0/0")
            send(cancel + project + b"f" + target.name.encode() + b"\r",
                 b"Opened " + target.name.encode())
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                pass
            else:
                raise AssertionError("Git child survived cancellation")
        target.unlink()
        (second / ".git").mkdir()  # Empty marker, no repository here.
        # Keep the staged section visible below untracked files, including
        # shell history created under the fixture HOME on macOS.
        with editor(other, "second project", size=(40, 132)) as (send, check):
            send(mx("magit-status"), b"Git repository")
            send(bytes(first) + b"/\r", b"*Magit*")
            send(b"q", b"Cancelled")
            send(find + bytes(sub) + b"/\r", b"Dired")
            send(mx("magit-status"), b"*Magit*")
            send(b"", b"Staged changes")
            (first / "refresh-me.txt").write_text("new")
            send(b"g", b"refresh-me.txt")
            send(b"q", b"Cancelled")
            send(find + bytes(first) + b"/\r", b"Dired")
            send(b"\x18g", b"*Magit*")
            send(b"q", b"Cancelled")
            send(b"\x18\x13", b"No changes need to be saved")
            send(b"\x18b" + other.name.encode() + b"\r", other.name.encode())
            check(b"", "second project", other)
        with editor(file, "text", PATH=str(root)) as (send, check):
            send(project + b"f", b"Files (Git unavailable)")
            send(cancel + project + b"rtext\rbad\r", b"Git")
            assert file.read_text() == "text"
    print("Project roots, search, reviewed replace, buffers, history and Git ignore rules passed")

# Exercise the shared source cache through searches and code analysis.
# A disk edit is visible even after a lookup of the same bytes and mtime.
with TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    (root / ".chez-project").touch()
    script = root / "main.scm"
    lib = root / "lib.scm"
    lib.write_bytes("(define 名 1)\r\n".encode())
    literal = b"\x1bsr"
    diagnostics = project + b"l"
    with editor(script, ";; helper\n") as (send, check):
        send(diagnostics, b"diagnostics  0")
        send(literal + b"absent\r", b"search  0")
        send(b")" + diagnostics, b"Unexpected closing delimiter")
        send(undo + diagnostics, b"diagnostics  0")
        before = lib.stat()
        def replace_bytes(data):
            assert len(data) == before.st_size
            lib.write_bytes(data)
            os.utime(lib, ns=(before.st_atime_ns, before.st_mtime_ns))

        for bad in (b"\xff", b"\x00"):
            replace_bytes(bad * before.st_size)
            send(literal + b"define\r", b"search  0  1 skipped")
        replace_bytes("(define 新 1)\r\n".encode())
        send(literal + "名\r".encode(), b"search  0")
        send(literal + "新\r".encode(), b"search  1")
        check("界".encode(), "(define 界 1)\r\n", lib)
        send(literal + "新\r".encode(), b"search  0")
        send(undo + diagnostics, b"diagnostics  0")
        send(literal + "新\r".encode(), b"search  1")
        check(b"", "(define 新 1)\r\n", lib)
    print("Shared project index, unsaved edits, same-size replacement and invalid sources passed")

# An earlier "yes" is provisional. Neither it nor "!" may publish a
# partial change if a target is rewritten during a later question.
with TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    (root / ".chez-project").touch()
    main, other = root / "main.scm", root / "other.scm"
    original = "(define before 1)\n"
    external = "(define before 2)\n"
    query = project + b"rbefore\rafter\r"
    question = b"Replace? y n ! q"
    for stale, companions in ((main, (other,)), (other, ()), (other, (other,))):
        other.write_text(original)
        with editor(main, original, companions=companions) as (send, check):
            send(query, question)
            send(b"y", question)
            stat = stale.stat()
            stale.write_text(external)
            os.utime(stale, ns=(stat.st_atime_ns, stat.st_mtime_ns))
            send(b"!", b"Source changed on disk")
            send(save_all, b"Saved 0 buffers")
            assert stale.read_text() == external
            assert (main if stale == other else other).read_text() == original
            if companions:
                # The second review starts after the rewrite. The open
                # file's saved text still does not match the disk.
                send(query + b"!", b"Source changed on disk")
                send(save_all, b"Saved 0 buffers")
    print("Open, closed and previously accepted stale project targets rejected as a group")
