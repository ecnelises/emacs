# SPDX-License-Identifier: GPL-3.0-or-later
"""Project commands across two roots, live buffers and an ignored Git path."""
from pathlib import Path
from tempfile import TemporaryDirectory
import os
import shutil
import subprocess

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
        send(b"q", b"Cancelled")
        send(project + b"dsrc\r", b"Dired   ~")
        send(b"q", b"Cancelled")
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
    if shutil.which("git"):
        subprocess.run(["git", "init", "-q", first], check=True,
                       env=dict(os.environ, HOME=str(root), GIT_CONFIG_NOSYSTEM="1"))
        (first / ".gitignore").write_text("*.skip\nbuild/\n")
        (first / "keep.skip").write_text("tracked")
        (first / "omit.skip").write_text("ignored")
        (first / ".hidden").write_text("dotfile")
        subprocess.run(["git", "-C", first, "add", "-f", "keep.skip"], check=True,
                       env=dict(os.environ, HOME=str(root), GIT_CONFIG_NOSYSTEM="1"))
        with editor(file, "text") as (send, check):
            send(project + b"fomit", b"Files 0/0")
            send(cancel + project + b"fkeep\r", b"Opened keep.skip")
            send(project + b"f.hidden\r", b"Opened .hidden")
            send(find + bytes(first / "omit.skip") + b"\r", b"omit.skip")
            send(b'\x1b:(member "omit.skip" (map path-last (project-files)))\r', b"=> #f")
            send(project + b"fomit", b"Files 0/0")
            send(cancel + project + b"gignored\r", b"regexp  0")
            send(project + b"rignored\rbad\r", b"Replaced 0 in 0 files")
        with editor(file, "text", PATH=str(root)) as (send, check):
            send(project + b"f", b"Files (Git unavailable)")
            send(cancel + project + b"rtext\rbad\r", b"Git")
            assert file.read_text() == "text"
    print("Project roots, search, reviewed replace, buffers, history and Git ignore rules passed")
