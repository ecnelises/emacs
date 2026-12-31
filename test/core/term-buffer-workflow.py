# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise live terminal buffers (M-x term): splits, line/char mode, search, SIGINT, save guard, close."""
import os
import time
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import cancel, editor, save
from org_upstream import mx

with TemporaryDirectory() as tmp:
    os.environ["SHELL"] = "/bin/sh"
    root = Path(tmp).resolve()
    doc = root / "note.txt"
    function_keys = b"\x1bOP\x1b[23;2~\x1b[24;5~"
    modified = b"\x1b[1;5D\x1b[1;2C\x1bb\x1bf\x1b\x7f"
    paste = b"\x1b[200~" + "中文\nabc".encode() + b"\x1b[201~"
    expected = function_keys + modified + paste
    (root / "keys.py").write_text(f"""import os, termios, tty
old = termios.tcgetattr(0)
try:
    tty.setraw(0)
    print("\\x1b[?2004hkeys-ready", flush=True)
    keys = bytearray()
    while len(keys) < {len(expected)}:
        keys.extend(os.read(0, 1))
    print("\\x1b[?2004l" + keys.hex(), flush=True)
finally:
    termios.tcsetattr(0, termios.TCSANOW, old)
""")
    with editor(root / "main.py", "alpha\nbeta\n") as (send, check):
        # 132 columns minus the terminal margin and a six-digit ruler.
        send(b"\x1b:(begin (set-local! 'display-line-numbers-width 6) 'wide)\r", b"=> wide")
        send(mx("term"), b"Term char mode")
        send(b"stty size\r", b"18 123")
        send(b"\x03;b", b" entries   C-c ; j")
        send(b"stty size\r", b"18 91")
        send(b"\x03;b", b"Sidebar closed")
        send(b"\x183", b"C-x o other pane")
        send(b"stty size\r", b"18 57")
        send(b"\x181", b"One pane")
        send(b"stty size\r", b"18 123")
        send(b"\x18k", b"Buffer closed")
        # Returning to source restores the labels and the hit coordinates.
        check(b"\x1b[<0;11;1M\x1b[<0;11;1m!", "al!pha\nbeta\n")
    with editor(doc, "hello") as (send, check):
        # M-x term opens *term: <dir>* in 'term major mode (char mode by default).
        send(mx("term"), b"Term char mode")
        send(b"stty size\r", b"18 131")
        send(b"printf 'buf-%s\\n' ok\r", b"buf-ok")
        send(b"python3 keys.py\r", b"keys-ready")
        # The child receives F1, Shift+F11 and Ctrl+F12 in char mode.
        send(b"\x1b[11~\x1b[23;2~\x1b[24;5~" + modified + paste, expected.hex().encode())
        # ANSI color/style sequences flow through VT into buffer decorations.
        colored = send(b"printf '\\033[31;1mRED-%s\\033[0m\\n' ANSI\r", b"RED-ANSI")
        assert b"\x1b[1m" in colored or b"\x1b[38;" in colored, colored[-400:]
        # C-x C-s refuses to save a terminal buffer.
        send(save, b"Terminal buffers cannot be saved")
        # Split with the file buffer, switch to it, edit & save while term stays visible.
        send(b"\x182\x18o\x18bnote.txt\r", b"hello")
        check(b"!", "!hello", doc)
        # From note.txt (leaving the first terminal visible above), open a
        # second independent terminal with C-u M-x term.
        send(b"\x15" + mx("term"), b"Term char mode")
        both = send(b"printf 'second-%s\\n' pty\r", b"second-pty")
        assert b"term  " in both or b"*term:" in both
        # Line mode: C-c C-j switches to read-only browsing, C-s searches scrollback, C-c C-k resumes char mode.
        send(b"\x03\x0a", b"Term line mode")
        send(b"\x13second-pty\r\r", b"second-pty")
        send(b"\x03\x0b", b"Term char mode")
        # Interrupt a running foreground command with C-c C-c.
        send(b"sleep 30\r", b"sleep 30")
        time.sleep(0.1)
        send(b"\x03\x03", b"^C")
        send(b"printf 'after-%s\\n' sigint\r", b"after-sigint")
        # Killing the second terminal buffer cleans up its PTY.
        send(b"\x18k", b"Buffer closed")
        # Clean up the first terminal buffer too.
        send(f"\x18b*term: {root.name}*\r".encode(), b"term  *term:")
        send(b"\x18k", b"Buffer closed")
        send(b"\x181", b"One pane")
        check(b"", "!hello", doc)

    # A split terminal keeps its process and remembers the originating
    # document. A prefix allocates a second shell, even in the same folder.
    with editor(doc, "main", "(import (cf runtime)) (set-default! 'evil-mode #t)") as (send, check):
        send(b"\x184t", b"Term char mode")
        send(b"export REVTEST=first; printf 'ready-%s\\n' one\r", b"ready-one")
        send(b"\x03\x1a", b"Returned to source")
        check(b"i!\x07", "!main")
        send(b"\x184t", b"Switched to terminal buffer")
        send(b"printf 'session-%s\\n' $REVTEST\r", b"session-first")
        send(b"\x03\x1a", b"Returned to source")
        send(b"\x15\x184t", b"Term char mode")
        send(b"printf 'new-%s\\n' ${REVTEST:-fresh}\r", b"new-fresh")
        send(b"\x03\x1a", b"Returned to source")
        check(b"A?\x07", "!main?")

print("Terminal buffer workflow passed")
