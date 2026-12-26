# SPDX-License-Identifier: GPL-3.0-or-later
"""Compiler columns after multi-byte source, through a live editor and build job."""
import os
from pathlib import Path
import shutil
from tempfile import TemporaryDirectory

from editor_pty import editor


def exercise(root, name, code, command, profile="", rebuild=True):
    with editor(root / name, code, profile, TMPDIR=str(root)) as (send, check):
        send(b"\x18pc" + command.encode() + b"\r", b"compile exited 1", 30)
        send(b"\x18pn", name.encode() + b":")
        send(b"\x03z:", b"Eval Scheme")
        send(b"(point)\r", f"=> {code.index('missing')}".encode())
        check(b"\x04" * len("missing") + b"42", code.replace("missing", "42"))
        if rebuild:
            send(b"\x18pc\r", b"compile exited 0", 30)


with TemporaryDirectory() as tmp:
    root = Path(tmp)
    (root / ".chez-project").touch()
    # The same line from tools reporting four different column conventions.
    for unit, column in (("auto", 4), ("utf-8", 9), ("utf-16", 5), ("display", 13)):
        exercise(root, "a.cpp", "a\n\t你😀missing\n",
                 f"echo 'a.cpp:2:{column}: problem'; exit 1",
                 f"(import (cf extensions)) (mode-default! 'cpp 'compilation-column-unit '{unit})",
                 rebuild=False)
    if shutil.which("clang++", path="/usr/bin:/bin"):
        exercise(root, "main.cpp", "int main() {\n  /* 你😀 */ return missing;\n}\n",
                 "clang++ -fsyntax-only main.cpp")
        print("Clang++ next-error, edit and rebuild passed")
    if os.environ.get("EMACS_TEST_SWIFT"):
        exercise(root, "main.swift", "func demo() -> Int { /* 你😀 */ return missing }\n",
                 "swiftc -typecheck -module-cache-path .cache main.swift")
        print("Swift next-error, edit and rebuild passed")
print("Compiler column conversions passed")
