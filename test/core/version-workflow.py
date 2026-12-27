# SPDX-License-Identifier: GPL-3.0-or-later
import json
import plistlib
from pathlib import Path
from subprocess import check_output
from tempfile import TemporaryDirectory
from editor_pty import editor, exe

data = json.loads(check_output([exe, "--version", "--json"]))
assert check_output([exe, "--version"], text=True).strip() == "Rev Emacs " + data["full"]
assert data["revision"] in check_output([exe, "--version", "--verbose"], text=True)
assert data["full"] in check_output([exe.with_name("emacsclient"), "--version"], text=True)
plist = exe.parent / "Rev Emacs.app/Contents/Info.plist"
if plist.exists():
    info = plistlib.loads(plist.read_bytes())
    assert data["base"] == info["CFBundleShortVersionString"]
    assert data["macBuild"] == info["CFBundleVersion"]
    assert data["full"] == info["CFBundleGetInfoString"]

with TemporaryDirectory() as tmp:
    with editor(Path(tmp) / "v.txt", "") as (send, check):
        send(b"\x1bxemacs-version\r", ("Rev Emacs " + data["version"]).encode())
        send(b"\x1bxdescribe-build\r", data["revision"].encode())
        send(b"q\x03z:", b"Eval Scheme")
        send(f"""(and (rev-feature? 'tty) (not (rev-feature? 'missing))
            (eq? (rev-platform) '{data['platform']}) (= (rev-api-version) {data['api']})
            (rev-version-at-least? (rev-version)) (not (rev-version-at-least? "9999.0.0"))
            (equal? (rev-build-revision) "{data['revision']}")
            (begin (require-rev-api! 1) (string-append "version-" "passed")))""".replace(
                "\n", " ").encode() + b"\r", b"version-passed")
