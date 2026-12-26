# SPDX-License-Identifier: GPL-3.0-or-later
"""Check Workbench build selection, diagnostics and transactional save format."""
import contextlib
import fcntl
import os
from pathlib import Path
import pty
import select
import struct
import subprocess
import sys
import tempfile
import termios
import time

from chez_source import source_command

embedded = sys.argv[1] == "--embedded"
startup_timeout = int(os.environ.get("CHEZ_TEST_STARTUP_TIMEOUT", 8 if embedded else 15))
if embedded:
    cmd = [Path(sys.argv[2]).resolve(), "-nw"]
    scheme = Path(sys.argv[3]).resolve()
else:
    cache, scheme, cmd = source_command(sys.argv[1:])
startup = (scheme / "init.scm").read_text()
save, all_files, reload_keys = b"\x18\x13", b"\x15\x18s", b"\x03,R"


@contextlib.contextmanager
def editor(*paths):
    master, slave = pty.openpty()
    pending = b""

    def send(keys, match, seconds=8):
        nonlocal pending
        os.write(master, keys)
        end = time.monotonic() + seconds
        while match not in pending:
            if not select.select([master], [], [], max(0, end - time.monotonic()))[0]:
                raise AssertionError((match, pending[-700:]))
            pending += os.read(master, 65536)
        pending = pending.split(match, 1)[1]

    try:
        fcntl.ioctl(master, termios.TIOCSWINSZ, struct.pack("HHHH", 15, 135, 0, 0))
        with subprocess.Popen([*cmd, *paths], env=env, stdin=slave, stdout=slave, stderr=slave) as child:
            try:
                send(b"", b"C-x C-s save", startup_timeout)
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
    home = Path(tmp).resolve()
    source = home / "Project β"
    source.mkdir()
    (source / ".chez-project").touch()
    profile = home / "personal.scm"
    env = {k: v for k, v in os.environ.items() if not k.startswith("CHEZ_EDITOR_")}
    env.update(HOME=str(home), XDG_CONFIG_HOME=str(home / "config"), CHEZ_EDITOR_PROFILE=str(profile),
               CHEZ_EDITOR_STATE=str(home / "state"), FORMAT_ROOT=str(source))
    # Check exact names and path predicates against the public mode registry
    # after it becomes live, without opening any real configuration files.
    profile.write_text(startup + r'''
(editor-file-mode! 'ruby (lambda (p) (equal? (path-last p) "Brewfile")) "#" 2)
(file-hook! 'visit
  (lambda (path text)
    (for-each
      (lambda (pair)
        (unless (eq? (mode-name (mode-for-file (car pair))) (cadr pair))
          (error 'mode-check "Wrong association" pair)))
      '(("Brewfile" ruby) ("Gemfile" ruby) ("Makefile" make)
        ("CMakeLists.txt" cmake) ("NotCMakeLists.txt" text)
        ("BUILD" python) ("BUILD.blade" python) ("go.mod" gomod)
        ("Dockerfile.dev" dockerfile) ("lib.rkt" racket)
        ("a/.ssh/config" ssh-config) ("a/.ssh/config.d/host.conf" ssh-config)
        ("other/config.d/host.conf" conf) ("other/config.d/unknown" text)
        ("example.ll" llvm) ("main.c" c) ("api.h" c) ("main.C" cpp)
        ("main.cc" cpp) ("api.hh" cpp) ("api.H" cpp) ("api.hxx" cpp)
        ("app.m" objc) ("app.mm" objcpp) ("Example.java" java)
        ("Example.cs" csharp) ("rule.awk" awk) ("main.pike" pike) ("types.idl" idl)
        ("query.sql" sql) ("example.xml" xml) ("script.pl" perl)
        ("startup.lisp" lisp) ("init.el" elisp) ("notes.org" org)
        ("t.td" tablegen) ("task.mir" mir) ("x.jsonc" jsonc)
        ("app.cjs" javascript) ("app.mts" typescript) ("env.toml" toml)))))
''')
    demo = source / "Example.swift"
    demo.write_text("main\n")
    target = source / "诊断.swift"
    target.write_text("head\nabc\n")
    (source / "Package.swift").write_text("never evaluated")
    (source / "report").write_text("printf '\\033[31m  --> 诊断.swift:2:2\\033[0m\\n'\n")
    with editor(demo) as send:
        send(b"\x18pc", b"[swift build]")
        send(b"sh report\r", b"compile exited 0")
        send(b"\x18pn", "诊断.swift:2:2".encode())
        send(b"!" + save, b"Saved")
        send(b"\x18pt", b"[swift test]")
        send(b"\x07", b"cancelled")
        profile.write_text(startup + '\n(editor-project! "Package.swift" "echo custom-build" "echo custom-test")\n')
        send(reload_keys, b"Reloaded Scheme")
        send(b"\x18pc", b"[echo custom-build]")
        send(b"\r", b"compile exited 0")
        send(b"\x18pO", b"custom-build")
        send(b"\x07\x18pt", b"[echo custom-test]")
        send(b"\x07", b"cancelled")
    assert target.read_text() == "head\na!bc\n"
    print("Reviewed build defaults, reload, colored diagnostics and project jump passed")

    first, second = source / "CMakeLists.txt", source / "second.cmake"
    sibling = home / (source.name + "-elsewhere")
    sibling.mkdir()
    outside = sibling / "CMakeLists.txt"
    for path in (first, second, outside):
        path.write_text("abc\n")
    configure = r'''
(editor-formatter! 'cmake "tr" "a-z" "A-Z")
(editor-format-on-save! 'cmake (getenv "FORMAT_ROOT"))
'''
    profile.write_text(startup + configure)
    with editor(first, second, outside) as send:
        send(b"a\x18\x1b[Cb\x18\x1b[Cc" + all_files, b"Saved 3 buffers")
        assert [p.read_text() for p in (first, second, outside)] == ["AABC\n", "BABC\n", "cabc\n"]
        # The active buffer was not a target. One undo reverses both formatters.
        profile.write_text(startup)
        send(reload_keys, b"Reloaded Scheme")
        send(b"\x18u" + all_files, b"Saved 2 buffers")
        assert [p.read_text() for p in (first, second, outside)] == ["aabc\n", "babc\n", "cabc\n"]
        send(b"\x1b\x1f" + all_files, b"Saved 2 buffers")
    assert [p.read_text() for p in (first, second)] == ["AABC\n", "BABC\n"]

    profile.write_text(startup + configure + r'''
(editor-formatter! 'cmake "/bin/sh" "-c"
  "if test \"$1\" = second.cmake; then cat; exit 7; else tr A-Z a-z; fi" "format" "%b")
''')
    with editor(first, second) as send:
        send(b"\x01X\x18\x1b[C\x01Y" + all_files, b"exited 7")
        assert [p.read_text() for p in (first, second)] == ["AABC\n", "BABC\n"]
        profile.write_text(startup)
        send(reload_keys, b"Reloaded Scheme")
        send(all_files, b"Saved 2 buffers")
    assert [p.read_text() for p in (first, second)] == ["XAABC\n", "YBABC\n"]

    profile.write_text(startup + configure)
    named = source / "named.cmake"
    with editor() as send:
        send(b"lower" + save + os.fsencode(named) + b"\r", b"Saved")
        send(b"\x01Z" + save, b"Saved")
    assert named.read_text() == "ZLOWER"
    (source / "link").symlink_to(sibling, target_is_directory=True)
    # A resolved parent outside the trusted root must be skipped too.
    with editor(source / "link" / "CMakeLists.txt") as send:
        send(b"\x01d" + save, b"Saved")
    assert outside.read_text() == "dcabc\n"

    # Remove three characters before both ends of a reversed selection.
    # Typing after the save must replace the last two letters, not append.
    profile.write_text(startup + configure + "\n(editor-formatter! 'cmake \"tr\" \"-d\" \" \")\n")
    selection = source / "selection.cmake"
    selection.write_text("   abcde\n")
    with editor(selection) as send:
        send(b"\x05\x00\x02\x02" + save, b"Saved")
        assert selection.read_text() == "abcde\n"
        send(b"X" + save, b"Saved")
    assert selection.read_text() == "abcX\n"
    # A formatter and subsequent cleanup operate in different coordinates.
    # Keep the selection on "de" and undo both changes in one step.
    profile.write_text(startup + configure + """
(import (only (cf extensions) mode-default!))
(mode-default! 'cmake 'delete-trailing-whitespace-mode #t)
""")
    raw = "abc  \ndef  \nghi  \n\n"
    selection.write_text(raw)
    with editor(selection) as send:
        send(b"\x0e\x00\x06\x06" + save, b"Saved")
        assert selection.read_text() == "ABC\nDEF\nGHI\n"
        send(b"X" + save, b"Saved")
        assert selection.read_text() == "ABC\nXF\nGHI\n"
        profile.write_text(startup)
        send(reload_keys, b"Reloaded Scheme")
        send(b"\x18u\x18u" + save, b"Saved")
        assert selection.read_text() == raw
    profile.write_text(startup + """
(import (only (cf extensions) mode-default!))
(mode-default! 'cmake 'delete-trailing-whitespace-mode #t)
""")
    trimmed = source / "trimmed.cmake"
    with editor() as send:
        send(b"trimmed  " + save + os.fsencode(trimmed) + b"\r", b"Saved")
        assert trimmed.read_text() == "trimmed"
    print("Trusted format-on-save, selection, Save All, undo/redo, rollback and Save As passed")

    # A delayed formatter must never hold the UI, publish a stale edit,
    # or write an early member of the batch when a later buffer changed.
    slow = configure + """
(editor-formatter! 'cmake "/bin/sh" "-c" "sleep 0.35; tr a-z A-Z")
"""
    profile.write_text(startup + slow)
    first.write_text("abc")
    second.write_text("xyz")
    with editor(first, second) as send:
        send(b"a\x18\x1b[Cb" + all_files, b"Format on save running")
        send(b"c", b"Stale format discarded")
        assert first.read_text() == "abc" and second.read_text() == "xyz"
        send(all_files, b"Format on save running")
        send(b"\x07", b"Cancelled Format on save")
        assert first.read_text() == "abc" and second.read_text() == "xyz"
        send(all_files, b"Format on save running")
        first.write_text("External edit")
        send(b"", b"File changed on disk")
        assert second.read_text() == "xyz"
        first.write_text("abc")
        send(all_files, b"Format on save running")
        profile.write_text(startup)
        send(reload_keys, b"Reloaded Scheme")
        send(all_files, b"Saved 2 buffers")
        assert first.read_text() == "aabc" and second.read_text() == "bcxyz"

    # While a Save As request is running another program can create the path.
    profile.write_text(startup + slow)
    race = source / "race.cmake"
    with editor() as send:
        send(b"local" + save + os.fsencode(race) + b"\r", b"Format on save running")
        race.write_text("theirs")
        send(b"", b"Destination exists")
        retry = source / "retry.cmake"
        send(save + os.fsencode(retry) + b"\r", b"Saved")
        assert race.read_text() == "theirs" and retry.read_text() == "LOCAL"
    print("Background save, conflicts, cancellation, reload and Save As races passed")
