# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise Browse URL without a real browser or network access."""
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor


def mx(name):
    return b"\x1bx" + name.encode() + b"\r"


with TemporaryDirectory() as tmp:
    home = Path(tmp)
    browser = home / "record URL"
    record = home / "visited"
    browser.write_text('#!/bin/sh\nset -eu\ntest "$#" = 1\nprintf %s "$1" > "$HOME/visited"\n')
    browser.chmod(0o700)
    url = "https://example.invalid:8080/dir(a)/文?q=$HOME&n=1#part"
    point, prompt = mx("browse-url-at-point"), mx("browse-url")
    with editor(home / "notes.txt", f"See ({url}).\n", CHEZ_EDITOR_BROWSER=str(browser)) as (send, _):
        send(point, b"No URL at point")
        send(b"\x159\x06" + point, b"Type yes")
        send(b"no\r", b"Cancelled")
        assert not record.exists()
        send(point + b"yes\r", b"Sent URL to browser")
        assert record.read_text() == url
        send(prompt + b"file:///tmp/test\r", b"Expected an HTTP")
        send(prompt + b"https://name@host.invalid/\r", b"Invalid HTTP link")
        send(prompt + b"mailto:a@example.invalid?subject=x\r", b"Expected a simple mail address")
        assert record.read_text() == url
        send(prompt + b"mailto:name+test@example.invalid\ryes\r", b"Sent URL to browser")
        assert record.read_text() == "mailto:name+test@example.invalid"

print("Literal URL transfer, prompt, cancellation and unsupported schemes passed")
