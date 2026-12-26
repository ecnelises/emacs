# SPDX-License-Identifier: GPL-3.0-or-later
"""Explicit macOS integration test with a private, dependency-free Swift package."""
from pathlib import Path
from tempfile import TemporaryDirectory
import time

from editor_pty import editor, undo


lsp = b"\x03l"
code = ("func square(_ x: Int) -> Int { x * x }\n"
        "func demo() -> Int { /*你😀*/ return square(6) }\n")
with TemporaryDirectory() as tmp:
    home = Path(tmp).resolve()
    root = home / "project"
    source = root / "Sources" / "Example" / "Example.swift"
    source.parent.mkdir(parents=True)
    (root / "Package.swift").write_text(
        '// swift-tools-version: 5.9\nimport PackageDescription\n'
        'let package = Package(name: "Example", targets: [.target(name: "Example")])\n')
    with editor(source, code, HOME=str(home), XDG_CONFIG_HOME=str(home), TMPDIR=str(home),
                CLANG_MODULE_CACHE_PATH=str(home / "clang"), XDG_CACHE_HOME=str(home / "cache")) as (send, check):
        send(b"\x18pcswift build -j 2\r", b"compile exited 0", 90)
        send(lsp + b"s", b"sourcekit-lsp ready", 15)
        send(lsp + b"n", b"No server diagnostics", 10)
        send(b"\x0e\x01\x13square\r\x02" + lsp + b".", b"Server definition")
        # The server may accept requests before it sees SwiftPM's index.
        for _ in range(40):
            _, marker = send(lsp + b"u", (b"References", b"No server locations"))
            if marker == b"References":
                break
            time.sleep(0.25)
        else:
            raise AssertionError("SourceKit-LSP did not publish the SwiftPM index")
        send(b":2:\r", b"Server reference")
        for apply in (False, True):
            rows = send(lsp + b"Rsquared\r", b"Review rename")
            assert b"Apply 2 edits in 1 file" in rows and b"Example.swift:2:37" in rows, rows
            if apply:
                send(b"\x0e\r", b"Renamed  2 edits in 1 file")
                assert source.read_text() == code
                check(b"", code.replace("square", "squared"))
                check(undo, code)
            else:
                send(b"\r", b"Rename cancelled")
                send(b"\x15\x18s", b"Saved 0 buffers")
        send(lsp + b"k", b"Language server stopped")
        send(b"\x18pc\r", b"compile exited 0", 90)
print("SwiftPM build, SourceKit diagnostics, definition, references, rename, undo and rebuild passed")
