# SPDX-License-Identifier: GPL-3.0-or-later
"""Send code to a live REPL without modifying the source document."""
from pathlib import Path
import sys
from tempfile import TemporaryDirectory

from editor_pty import editor

switch, region, current, last = b"\x03\x1a", b"\x03\x12", b"\x03\x04", b"\x03\x05"
load = b"\x03\x0c"
yes, end = b"yes\r", b"\x1b>"

with TemporaryDirectory(prefix="Live interpreters 测试 ") as tmp:
    root = Path(tmp)
    source = "(define x 1058) (set! x 0)\r\n#;(+ 1 1) (+ x 5)\r\n"
    with editor(root / "example.scm", source) as (send, check):
        send(region, b"Select a region")
        send(current + b"no\r", b"Cancelled")
        # The first command only sends the definition on the left.
        send(current + yes, b"chez>")
        send(switch, b"Returned to source")
        send(end + last + yes, b"1063")
        send(switch, b"Returned to source")
        # C-c z z uses the separate full-screen PTY with identical argv.
        send(b"\x03zz", b"chez>")
        send(b"(define x 27)\r", b"chez>")
        send(b"\x1d", b"Terminal hidden")
        send(switch, b"REPL   C-c C-z")
        send(b"(+ x 8)\r", b"1066")
        send(b"\x03\x0a", b"Term line mode")
        send(switch, b"Returned to source")
        check(b"", source)

    # Saving, external replacement during confirmation, and actual
    # interpreter input all use the same literal path.
    script = root / 'say "hello" \\ 例.scm'
    definition = "(define loaded 3564)\n"
    with editor(script, definition) as (send, check):
        send(b" " + load, b"Save or reconcile")
        check(b"", " " + definition)
        send(load, b"Type yes")
        script.write_text("(exit)\n")
        send(yes, b"Save or reconcile")
        script.write_text(" " + definition)
        send(load + yes, b"chez>")
        send(b"(+ loaded 13)\r", b"3577")
        send(switch, b"Returned to source")
        check(b"", " " + definition)

    # Test mode keys and PTY input on builders without these interpreters.
    # The recorder also checks literal argv and the child's directory.
    recorder = root / "probe program"
    recorder.write_text("""
import sys
assert sys.argv[1:] == ['literal $HOME & arg']
for i, line in enumerate(sys.stdin):
    with open('received', 'a') as f:
        f.write(line)
    print('line-received-', i + 1, sep='', flush=True)
""")
    output = root / "received"
    for extension, mode, text, expected in [
        ("ml", "ocaml", 'let s = {a|;;|a}\r\nlet z = 1;;\r\n', 'let s = {a|;;|a};;\nlet z = 1;;\n'),
        ("rkt", "racket", "#lang racket/base\n(define k 41)\n'(+ k 1)\n", "(define k 41)\n'(+ k 1)\n"),
    ]:
        profile = f"""(editor-runner! '{mode} 'repl "{sys.executable}" "{recorder}" "literal $HOME & arg")"""
        with editor(root / ("test." + extension), text, profile) as (send, check):
            if mode == "racket":
                send(b"\x18h" + region, b"Use C-c C-k for a #lang module")
                send(b"\x07\x1b<\x0e" + current + yes, b"line-received-1")
            else:
                send(b"\x00\x05" + region + yes, b"line-received-1")
            send(switch, b"Returned to source")
            send(end + b"\x18\x05" + yes, b"line-received-2")
            assert output.read_bytes() == expected.encode(), output.read_bytes()
            send(b"\x18k", b"Buffer closed")
            check(b"", text)
            output.unlink()
    with editor(root / "broken.scm", "(a\n") as (send, check):
        send(current, b"Unbalanced expression")
        send(b"\x18h" + region, b"Unclosed delimiter")

print("Persistent interpreter buffers, literal input and source switching passed")
