# SPDX-License-Identifier: GPL-3.0-or-later
"""Follow Markdown links using real files and the editor's jump history."""
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, undo


def mx(name):
    return b"\x1bx" + name.encode() + b"\r"


follow, jump = b"\x03\x0f", b"\x03\x0a"
next_link, previous = b"\x1bn", b"\x1bp"
start, end, go_back = b"\x1b<", b"\x1b>", b"\x1b,"
copy, yank = mx("markdown-copy-link-at-point-as-kill"), b"\x19"
switch = b"\x18b"

with TemporaryDirectory(prefix="Rev links ") as tmp:
    home = Path(tmp)
    source = home / "notes.md"
    text = ("[start](#%E4%B8%AD%E6%96%87-title-1)\r\n# 中文 Title\r\n"
            "~~~txt\r\n# 中文 Title\r\n~~~\r\n中文 Title\r\n===\r\n")
    with editor(source, text) as (_, check):
        check(follow + b"!", text.replace("\r\n中文 Title", "\r\n!中文 Title"))
        check(undo + go_back + b"!", "!" + text)

    ref = "[Guide][A  B]\n\n[a b]: <a b.md> 'Guide'\n"
    with editor(source, ref) as (_, check):
        check(jump + b"!", ref.replace("[a b]", "![a b]"))
        check(undo + start + b"\x0e\x0e" + jump + b"!", "!" + ref)
        check(undo + start + copy + end + yank, ref + "a b.md")

    text = ("code ##\n    [skip](a)\n~~~\n[hidden](a)\n~~~\n"
            "\x60[x](a)\x60 [one](a) ![two](b)\n[three](c)\n")
    with editor(source, text) as (_, check):
        check(next_link + b"!", text.replace("[one]", "![one]"))
        check(undo + start + b"\x153" + next_link + previous + b"!", text.replace("![two]", "!![two]"))
        check(undo + start + b"Z" + next_link + b"!", "Z" + text.replace("[one]", "![one]"))

    other = home / "例 (1)#.md"
    original = "# First\r\n## Target title\r\nbody\r\n"
    for target in ("例%20(1)%23.md#target-title", other.as_uri() + "#L2", "<例 (1)%23.md#target-title>"):
        other.write_bytes(original.encode())
        link = f"[see]({target} \"optional title\")\n"
        with editor(source, link) as (_, check):
            check(follow + b"!", original.replace("## Target", "!## Target"), other)
            check(go_back + b"+", "+" + link)

    # Resolve a heading from the current buffer even when the disk has
    # no such heading. The jump must preserve its pending edits.
    live = home / "live.md"
    live.write_text("body\n")
    with editor(source, "[here](live.md#fresh)", companions=[live]) as (_, check):
        check(switch + b"live.md\r" + end + b"# Fresh" + switch + b"notes.md\r" +
              follow + b"!", "body\n!# Fresh", live)

    for value, reason in [
        ("[missing](no-such-file.md)", b"existing local file"),
        ("[missing](live.md#lost)", b"anchor not found"),
        ("[ref][bad]", b"Undefined Markdown reference"),
        ("[x](custom:command)", b"local Markdown file"),
        ("[x](%2f%2fhost/share)", b"local Markdown file"),
        ("[x](file://other.invalid/note)", b"local file URI"),
        ("\x60[example](#name)\x60", b"No Markdown link"),
    ]:
        with editor(source, value) as (send, check):
            send(follow, reason)
            check(b"!", "!" + value)
    assert not (home / "no-such-file.md").exists()

    browser = home / "url recorder"
    log = home / "seen"
    browser.write_text('#!/bin/sh\nset -eu\ntest "$#" = 1\nprintf %s "$1" > "$HOME/seen"\n')
    browser.chmod(0o700)
    url = "https://example.invalid/a(b)?q=1&v=$HOME"
    with editor(source, f"[web]({url})", CHEZ_EDITOR_BROWSER=str(browser)) as (send, _):
        send(follow + b"no\r", b"Cancelled")
        assert not log.exists()
        send(follow + b"yes\r", b"Sent URL to browser")
        assert log.read_text() == url

print("Markdown links, anchors, reference labels, local files and navigation history passed")
