# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise Workbench services through a PTY with only offline helpers on PATH."""
import contextlib
import fcntl
import json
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

editor, scheme = map(Path, sys.argv[1:3])


@contextlib.contextmanager
def session(root, source, **variables):
    # In particular, neither gh credentials nor a developer's init.ss or
    # FreshRSS helper can leak into this test.
    env = dict(HOME=str(root), PATH=str(root), XDG_CONFIG_HOME=str(root),
               CHEZ_EDITOR_STATE=str(root / "state"), **variables)
    master, slave = pty.openpty()
    pending = b""

    def step(keys, marker):
        nonlocal pending
        if keys:
            os.write(master, keys)
        until = time.monotonic() + 5
        while marker not in pending:
            if not select.select([master], [], [], max(0, until - time.monotonic()))[0]:
                raise AssertionError((marker, pending[-900:]))
            pending += os.read(master, 65536)
        before, pending = pending.split(marker, 1)
        return before

    try:
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 20, 100, 0, 0))
        with subprocess.Popen([editor.resolve(), "-nw", source], stdin=slave, stdout=slave,
                              stderr=slave, cwd=root, env=env) as child:
            try:
                step(b"", b"C-x C-s save")
                yield step
                step(b"\x18\x03", b"\x1b[?1049l")
                assert child.wait(timeout=3) == 0
            finally:
                if child.poll() is None:
                    child.kill()
    finally:
        os.close(slave)
        os.close(master)


def executable(path, body):
    path.write_text("#!/bin/sh\nset -eu\n" + body)
    path.chmod(0o700)


with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    source = root / "article.txt"
    source.write_text("unchanged\n")
    with session(root, source) as step:
        step(b"\x03r", b"CHEZ_EDITOR_FRESHRSS")
        step(b"\x03G\r", b"gh auth status")
        step(b"\x03Gother\r", b"Repository (owner/name)")
        step(b"--invalid/name\r", b"Expected owner/name")

    gh = root / "gh"
    helper = root / "feed helper"
    feed = root / "stream.json"
    log = root / "called"
    executable(gh, r'''
printf '%s\n' "$*" >>called
case "$1 $2" in
  "pr list") echo '[{"number":7,"title":"Fix test","state":"OPEN","author":{"login":"dev"}}]' ;;
  "pr view") echo '{"number":7,"title":"Fix test","body":"PR description","comments":[{"body":"LGTM","author":{"login":"reviewer"}}]}' ;;
  "pr diff") i=0; while [ "$i" -lt 181 ]; do echo "context $i"; i=$((i+1)); done; echo '+revised line' ;;
  "issue list") echo '[]' ;;
  *) exit 1 ;;
esac
''')
    executable(helper, 'test "$#" -eq 0\n/bin/cat stream.json\n')
    feed.write_text(json.dumps({"items": [
        {"origin": {"title": "Local news"}, "title": "Offline test",
         "alternate": [{"href": "https://example.invalid/post"}],
         "summary": {"content": "<p>Read &amp; enjoy &#x1F34E;</p>第二段"}}]}))
    with session(root, source, CHEZ_EDITOR_FRESHRSS=str(helper)) as step:
        assert not log.exists()
        step(b"\x03Gother\rtest/project\r", b"Open pull requests")
        step(b"open pull\r", b"Fix test")
        step(b"\r", b"PR description")
        step(b"", b"@reviewer")
        step(b"", b"LGTM")
        step(b"show diff\r", b"Next page")
        step(b"next page\r", b"+revised line")
        step(b"\r", b"PR description")
        step(b"\r", b"Fix test")
        step(b"done\r\x03G\r", b"No matching GitHub items")
        assert log.read_text().splitlines() == [
            "pr list --state open --limit 50 --json number,title,state,author --repo test/project",
            "pr view 7 --json number,title,state,author,url,body,comments --repo test/project",
            "pr diff 7 --color=never --repo test/project",
            "issue list --state open --limit 50 --json number,title,state,author",
        ]
        step(b"\x03r", b"Local news  Offline test")
        step(b"\r", b"https://example.invalid/post")
        step(b"", "Read & enjoy 🍎".encode())
        step(b"", "第二段".encode())
        step(b"\r", b"FreshRSS unread")
        feed.write_text('{"items":42}')
        step(b"refresh\r", b"Expected an array")
        feed.write_text('not JSON')
        step(b"\x03r", b"Invalid JSON")
        executable(helper, 'echo "private data" >&2\nexit 1\n')
        assert b"private data" not in step(b"\x03r", b"FreshRSS failed")
        step(b"!\x18\x13", b"Saved")
    assert source.read_text() == "!unchanged\n"

    # Profile templates select a destination before any edit. Agenda checks
    # both live unsaved buffers and disk-only files, rejecting stale jumps.
    notes, tasks = root / "notes.org", root / "tasks.org"
    original = b"* Notes\r\n* TODO Review"
    notes.write_bytes(original)
    tasks.write_text("#+begin_src\n* TODO Ignore\n#+end_src\n* TODO Deploy\n"
                     "DEADLINE: <2026-12-24 Thu>\n")
    profile = root / "init.ss"
    custom = (scheme / "init.ss").read_text().replace(
        "(org-commands)", r'''(org-commands "archive.org" "~/notes.org"
            '(("Task" . "* TODO %?\nSCHEDULED: %t") ("Note" . "* %?\n%U 100%%")))''').replace(
        "(consult-commands)", '(consult-commands "~/notes.org" "~/tasks.org" "notes.org")')
    profile.write_text(custom)
    with session(root, source, CHEZ_EDITOR_PROFILE=str(profile)) as step:
        step(b"\x03a", b"Open TODOs 1/2")
        tasks.write_text(tasks.read_text().replace("Deploy", "Deploy again"))
        step(b"deadline\r", b"Result changed on disk")
        step(b"\x03o", b"Org capture")
        step(b"note\r", b"New Org task")
        step("摘录%U\r".encode(), b"Task added")
        assert notes.read_bytes() == original
        step(b"\x1f\x18\x13", b"Saved")
        assert notes.read_bytes() == original
        step(b"\x18r\x18\x13", b"Saved")
        captured = notes.read_bytes()
        assert captured.startswith(original + "\r\n* 摘录%U\r\n[".encode())
        assert captured.endswith(b"] 100%\r\n")
        step(b"\x03otask\rLive\r", b"Task added")
        step(b"\x03a", b"Open TODOs 1/3")
        step(b"scheduled live\r\x03\x14\x18\x13", b"Saved")
        assert b"* DONE Live\r\nSCHEDULED: <" in notes.read_bytes()
        step(b"\x03adeadline\r\x03\x14\x18\x13", b"Saved")
        assert "* DONE Deploy again" in tasks.read_text()
        assert "* TODO Ignore" in tasks.read_text()
        profile.write_text(custom.replace("%t", "%z"))
        step(b"\x03,R", b"Unknown capture template escape")
        step(b"\x03o", b"Org capture")
        step(b"\x07", b"Cancelled")
        profile.write_text(custom.replace("(service-commands)", "'()"))
        step(b"\x03,R", b"Reloaded Scheme profile")
        step(b"\x03r", b"Unbound key C-c r")
    print("Offline GitHub, FreshRSS, Org capture, agenda and profile reload passed")
