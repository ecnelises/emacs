# SPDX-License-Identifier: GPL-3.0-or-later
"""The tutorial, editable profile, preview and rollback in a real terminal."""
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, save, scheme, undo

preview = b"\x03zp"
restore = b"\x03zu"
reload_profile = b"\x03,R"
yes = b"yes\r"
switch = b"\x18b"
wrap = b"\x03j"


def paste(text):
    return b"\x1b[200~" + text.encode() + b"\x1b[201~"


with TemporaryDirectory() as directory:
    root = Path(directory).resolve()
    file = root / "example.org"
    profile = root / "revemacs" / "init.scm"
    original = "山海经🌱"
    with editor(file, original, size=(36, 124)) as (send, check):
        send(preview, b"Open Learn Scheme")
        send(b"\x03W", b"Learn Scheme")
        send(b"l", b"C-c z p preview")
        send(preview, b"Run trusted Scheme")
        send(b"no\r", b"Cancelled")
        send(wrap, b"Unbound key C-c j")
        send(preview + yes, b"Preview active")
        send(switch + b"example.org\r", b"example.org")
        check(b"\x18h" + wrap, "[" + original + "]")
        check(undo, original)
        send(reload_profile, b"Reloaded Scheme profile")
        send(wrap, b"Unbound key C-c j")
        send(b"\x03Wi", b"Create configuration")
        send(b"no\r", b"Cancelled")
        assert not profile.parent.exists()
        send(b"\x03Wi", b"Create configuration")
        send(yes, b"C-c z p preview")
        assert not profile.exists()
        send(preview + yes, b"Preview active")
        send(save, b"Saved")
        assert profile.read_bytes() == (scheme / "init.scm").read_bytes()
        send(reload_profile, b"Reloaded Scheme profile")

    base = profile.read_text()
    extra = """
(import (cf extensions))
(define-interactive (wrap ctx) "Bracket" (insert! "[" (region-string) "]"))
(global-set-key! "C-c j" 'wrap)
"""
    with editor(file, original, size=(32, 124)) as (send, check):
        send(b"\x03Wi", b"C-c z p preview")
        send(b"\x1b>" + paste(extra) + preview + yes, b"Preview active")
        assert profile.read_text() == base
        # A failure must neither leak a replacement binding nor lose the
        # last successful preview. Check line numbers with Chinese comments.
        line = (base + extra).count("\n") + 3
        bad = ';; 错误示例 🌱\n(global-set-key! "C-c j" #f)\n(error \'bad "Try again")\n'
        send(b"\x1b>" + paste(bad) + preview + yes, f"Preview line {line}: Try again".encode())
        send(b"\x03z:(point)\r", f"=> {len(base + extra) + bad.index('(error')}".encode())
        send(switch + b"example.org\r", b"example.org")
        check(b"\x18h" + wrap, "[" + original + "]")
        check(undo, original)
        send(b"\x03Wi", b"C-c z p preview")
        send(restore + b"no\r", b"Cancelled")
        send(restore + yes, b"Restored source")
        check(b"", base + extra, profile)
        send(b"\x1b>" + paste(";; comment\n(incomplete") + preview + yes,
             f"Preview line {line - 1}:".encode())
        send(restore + yes, b"Restored source")
        check(b"", base + extra, profile)
        send(reload_profile, b"Reloaded Scheme profile")

    with editor(file, original, CHEZ_EDITOR_PROFILE=str(profile)) as (send, check):
        check(b"\x18h" + wrap, "[" + original + "]")
        check(undo, original)

    profile.write_text(base + "\n(import (cf extensions))\n(set-default! 'ui-language 'zh-CN)\n")
    with editor(file, original, size=(36, 124)) as (send, check):
        send(b"\x03W", "学习 Scheme".encode())
        send(b"l", "山海经".encode())
        send(preview, "运行可信".encode())
        send(yes, "预览已生效".encode())
        send(switch + b"example.org\r", b"example.org")
        check(b"\x18h" + wrap, "《" + original + "》")
