# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise Workbench services through a PTY with only offline helpers on PATH."""
import base64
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
    # In particular, neither gh credentials nor a developer's init.scm or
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
        step(b"\x03m", b"CHEZ_EDITOR_MAILDIR")
        step(b"\x03r", b"CHEZ_EDITOR_FRESHRSS")
        step(b"\x03G\r", b"gh auth status")
        step(b"\x03;G", b"No GitHub repository for this file")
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
         "summary": {"content": '<p title="a > b">Read &amp; enjoy &#x1F34E;</p>'
                                '<style>hidden</style><script>hidden</script>第二段 1 < 2'}}]}))
    with session(root, source, CHEZ_EDITOR_FRESHRSS=str(helper)) as step:
        # CSI-u C-; g opens the general picker without resolving a repository.
        step(b"\x1b[59;5ug", b"Other repository")
        assert not log.exists()
        step(b"other\rtest/project\r", b"Open pull requests")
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
        assert b"hidden" not in step(b"", "第二段 1 < 2".encode())
        step(b"\r", b"FreshRSS unread")
        feed.write_text('{"items":42}')
        step(b"refresh\r", b"Expected an array")
        feed.write_text('not JSON')
        step(b"\x03r", b"Invalid JSON")
        executable(helper, 'echo "private data" >&2\nexit 1\n')
        assert b"private data" not in step(b"\x03r", b"FreshRSS failed")
        step(b"!\x18\x13", b"Saved")
    assert source.read_text() == "!unchanged\n"

    # C-; G resolves the visited file's directory, using the configured
    # executable even when PATH has a different gh. Never trust file text.
    checkout = root / "nested checkout"
    checkout.mkdir()
    readme = checkout / "README.md"
    readme.write_text("https://github.invalid/other/repo\n")
    repo = checkout / "repo.json"
    repo.write_text('{"nameWithOwner":"local-user/current.repo"}')
    calls = checkout / "calls"
    binary = root / "custom gh"
    executable(binary, r'''
printf '%s\n' "$*" >>calls
case "$1 $2" in
  "repo view") /bin/cat repo.json ;;
  "issue view") echo '{"number":42,"title":"Current ticket","comments":[]}' ;;
  *) exit 1 ;;
esac
''')
    profile = root / "github.scm"
    profile.write_text((scheme / "init.scm").read_text().replace(
        "(service-commands)", '(service-commands #f #f (path-build (getenv "HOME") "custom gh"))'))
    with session(root, readme, CHEZ_EDITOR_PROFILE=str(profile)) as step:
        step(b"\x03;g", b"Other repository")
        step(b"\x07", b"Cancelled")
        assert not calls.exists()
        step(b"\x1b[59;5uG", b"local-user/current.repo")
        step(b"issue by number\r42\r", b"Current ticket")
        step(b"\r", b"GitHub")
        repo.write_text('{"nameWithOwner":"--bad/name"}')
        step(b"\x03;G", b"Invalid GitHub repository")
        repo.write_text("invalid")
        step(b"\x1b[27;5;59~G", b"Invalid JSON from service")
        assert calls.read_text().splitlines() == [
            "repo view --json nameWithOwner",
            "issue view 42 --json number,title,state,author,url,body,comments --repo local-user/current.repo",
            "repo view --json nameWithOwner",
            "repo view --json nameWithOwner",
        ]
    assert readme.read_text() == "https://github.invalid/other/repo\n"

    # Read a bounded local snapshot, without changing flags or making a
    # draft. Search the body without displaying it in the summary.
    mail = root / "sample mail"
    for folder in ("cur", "new", "tmp"):
        (mail / folder).mkdir(parents=True)
    (mail / "new" / "1").write_bytes(
        b"Subject: =?UTF-8?Q?Quick_=E9=9B=AA?=\r\nFrom: Ada\r\n <ada@example.invalid>\r\n"
        b"Content-Transfer-Encoding: quoted-printable\r\n\r\nSee secret=\r\nword =E2=9C=93\r\n")
    (mail / "cur" / "2:2,S").write_bytes(
        b"Subject: =?utf-8?B?5paw6Ze7?=\nContent-Type: text/html; charset=UTF-8\n"
        b"From: Bob\nContent-Transfer-Encoding: base64\n\n" +
        base64.b64encode(b"<p>Red &amp; green</p>"))
    (mail / "example.eml").write_text("Subject: Standalone\nFrom: Casey\n\nStandalone body\n")
    (mail / "mixed.eml").write_text(
        'Subject: Nested example\nContent-Type: multipart/mixed;\n boundary="AbC"\n\n'
        '--AbC\nContent-Type: text/plain\nContent-Disposition: attachment; filename=ignored\n\n'
        'Attachment only\n--AbC\nContent-Type: multipart/alternative; boundary=Sub\n\n'
        '--Sub\nContent-Type: text/plain\n\nFirst inline text\n'
        '--Sub\nContent-Type: text/html\n\nSecond variant\n--Sub--\n--AbC--\n')
    ignored = mail / "tmp" / "ignored"
    ignored.write_text("Subject: Never opened\n\nNever shown\n")
    (mail / "link.eml").symlink_to(ignored)
    (mail / "large.eml").write_text("Subject: Large\n\n" + "x" * 524289)
    snapshot = {p: p.read_bytes() for p in mail.rglob("*") if p.is_file()}
    with session(root, source, CHEZ_EDITOR_MAILDIR=str(mail)) as step:
        summary = step(b"\x03m", b"Mail (partial) 1/7")
        assert "Quick 雪".encode() in summary and "新闻".encode() in summary
        assert b"secretword" not in summary and b"Never opened" not in summary
        step(b"?\r", b"Mail help")
        step(b"\r", b"Mail (partial)")
        step(b"secretword ada\r", "See secretword ✓".encode())
        step(b"q\r", b"Mail (partial)")
        step(b"green\r", b"Red & green")
        step(b"q\rstandalone\r", b"Standalone body")
        step(b"q\rnested\r", b"Subject: Nested example")
        part = step(b"", b"Local message")
        assert b"First inline text" in part and b"Attachment only" not in part
        assert b"Second variant" not in part
        step(b"q\rq\r", b"Mail closed")
    assert snapshot == {p: p.read_bytes() for p in mail.rglob("*") if p.is_file()}
    assert source.read_text() == "!unchanged\n"
    mail_profile = root / "mail.scm"
    mail_profile.write_text((scheme / "init.scm").read_text().replace(
        "(service-commands)", '(service-commands #f (path-build (getenv "HOME") "sample mail"))'))
    with session(root, source, CHEZ_EDITOR_PROFILE=str(mail_profile)) as step:
        step(b"\x03m", b"Mail (partial) 1/7")
        for idx in range(185):
            (mail / "cur" / str(idx)).write_text(f"Subject: Batch {idx}\n\nPlain text")
        step(b"refresh mailbox\r", b"Mail (partial) 1/183")
        step(b"\x07", b"Cancelled")

    # Profile templates select a destination before any edit. Agenda checks
    # both live unsaved buffers and disk-only files, rejecting stale jumps.
    notes, tasks = root / "notes.org", root / "tasks.org"
    original = b"* Notes\r\n* TODO Review"
    notes.write_bytes(original)
    tasks.write_text("#+begin_src\n* TODO Ignore\n#+end_src\n* TODO Deploy\n"
                     "DEADLINE: <2026-12-24 Thu>\n")
    profile = root / "init.scm"
    custom = (scheme / "init.scm").read_text().replace(
        "(org-commands)", r'''(org-commands "archive.org" "~/notes.org"
            '(("Task" . "* TODO %?\nSCHEDULED: %t") ("Note" . "* %?\n%U 100%%")))''').replace(
        "(consult-commands)", '(consult-commands "~/notes.org" "~/tasks.org" "notes.org")')
    profile.write_text(custom)
    with session(root, source, CHEZ_EDITOR_PROFILE=str(profile)) as step:
        step(b"\x03ao", b"Open TODOs 1/2")
        tasks.write_text(tasks.read_text().replace("Deploy", "Deploy again"))
        step(b"deadline\r", b"Result changed on disk")
        step(b"\x03o", b"Org capture")
        step(b"note\r", b"New Org task")
        step("摘录%U\r".encode(), b"Task added")
        assert notes.read_bytes() == original
        step(b"\x1f\x18\x13", b"Saved")
        assert notes.read_bytes() == original
        step(b"\x1b\x1f\x18\x13", b"Saved")
        captured = notes.read_bytes()
        assert captured.startswith(original + "\r\n* 摘录%U\r\n[".encode())
        assert captured.endswith(b"] 100%\r\n")
        step(b"\x03otask\rLive\r", b"Task added")
        step(b"\x03ao", b"Open TODOs 1/3")
        step(b"scheduled live\r\x03\x14\x18\x13", b"Saved")
        assert b"* DONE Live\r\nSCHEDULED: <" in notes.read_bytes()
        step(b"\x03aodeadline\r\x03\x14\x18\x13", b"Saved")
        assert "* DONE Deploy again" in tasks.read_text()
        assert "* TODO Ignore" in tasks.read_text()
        profile.write_text(custom.replace("%t", "%z"))
        step(b"\x03,R", b"Unknown capture template escape")
        step(b"\x03o", b"Org capture")
        step(b"\x07", b"Cancelled")
        profile.write_text(custom.replace("(service-commands)", "'()"))
        step(b"\x03,R", b"Reloaded Scheme profile")
        step(b"\x03r", b"Unbound key C-c r")
    profile.write_text(custom.replace("(consult-commands ", "(consult-commands #t ").replace(
        "(service-commands)", '(service-commands (path-build (getenv "HOME") "feed helper"))'))
    source.write_text("before\nmatch here\nafter\n")
    with session(root, source, CHEZ_EDITOR_PROFILE=str(profile)) as step:
        step(b"\x03r", b"FreshRSS failed")
        step(b"\x03aoreview\r", b"Preview notes.org")
        step(b"back\r", b"Open TODOs 1/1")
        step(b"\x07", b"Cancelled")
        # No implicit visit of the closed agenda file, even after Back.
        step(b"\x1bsL", b"All lines 1/3")
        step(b"match\r", b"=> match here")
        step(b"", b"after")
        step(b"\x07", b"Cancelled")
        step(b"!\x18\x13", b"Saved")
        assert source.read_text().startswith("!before")
        step(b"\x1bslmatch\r", b"Preview article.txt")
        step(b"after\r!\x18\x13", b"Saved")
        assert source.read_text().endswith("!after\n")
        step(b"\x03aoreview\r", b"Preview notes.org")
        step(b"\r\x1bgireview\r", b"Preview notes.org")
        step(b"\r\x1bsp", b"Consult preview off")
        step(b"\x03aoreview\r\x03\x14\x18\x13", b"Saved")
        assert b"* DONE Review" in notes.read_bytes()
    print("Offline GitHub, FreshRSS, mail, Org capture, agenda, preview and profile reload passed")
