# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise actual Meta keys, directional regions, hooks and narrowing on a PTY."""
import fcntl
import os
from pathlib import Path
import pty
import select
import struct
import subprocess
import sys
from tempfile import TemporaryDirectory
import termios
import time

embedded = sys.argv[1] == "--embedded"
command = [Path(sys.argv[2]).resolve(), "-nw"] if embedded else sys.argv[1:]
scheme = Path(sys.argv[3]).resolve() if embedded else Path(sys.argv[-2]).resolve().parent
profile = (scheme / "init.scm").read_text()
right, left = b"\x1b[1;3C", b"\x1b[1;3D"
up, down = b"\x1b[1;3A", b"\x1b[1;3B"
extend = b"\x1b[1;4"
undo, redo, cancel = b"\x18u", b"\x1b\x1f", b"\x07"
save, quit_keys = b"\x18\x13", b"\x18\x03"


def check(source, keys, expected, hook="", suffix="md"):
    with TemporaryDirectory() as tmp:
        path = Path(tmp, "例." + suffix)
        path.write_bytes(source.encode())
        env = {k: v for k, v in os.environ.items() if not k.startswith("CHEZ_EDITOR_")}
        env.update(HOME=tmp, CHEZ_EDITOR_STATE=str(Path(tmp, "state")), XDG_CONFIG_HOME=tmp)
        if hook:
            override = Path(tmp, "keys.scm")
            override.write_text(profile + "\n" + hook)
            env["CHEZ_EDITOR_PROFILE"] = str(override)
        master, slave = pty.openpty()
        log = b""

        def wait(marker):
            nonlocal log
            deadline = time.monotonic() + 8
            while marker not in log:
                if not select.select([master], [], [], max(0, deadline - time.monotonic()))[0]:
                    raise AssertionError((keys, marker, log[-650:]))
                data = os.read(master, 65536)
                assert data, log[-650:]
                log += data

        try:
            fcntl.ioctl(master, termios.TIOCSWINSZ, struct.pack("HHHH", 14, 94, 0, 0))
            with subprocess.Popen([*command, path], env=env, stdin=slave, stdout=slave, stderr=slave) as child:
                try:
                    wait(b"C-x C-s save")
                    payload = keys + save + quit_keys
                    while payload:
                        payload = payload[os.write(master, payload):]
                    wait(b"\x1b[?1049l")
                    assert child.wait(timeout=2) == 0, log[-650:]
                finally:
                    if child.poll() is None:
                        child.kill()
        finally:
            os.close(master)
            os.close(slave)
        data = path.read_bytes()
        assert data == expected.encode(), (keys, data[:100], log[-650:])
        return log


# Combining marks belong to their word. Emoji and punctuation separate words.
check("alpha_1 e\u0301 👩‍💻中文", right + extend + b"CX", "alpha_1X 👩‍💻中文")
check("alpha_1 e\u0301 👩‍💻中文", b"\x1b>" + left + b"!", "alpha_1 e\u0301 👩‍💻!中文")
# Exchange preserves the anchor on the opposite side when extending again.
check("one two three", right + extend + b"C\x18\x18" + extend + b"DX", "X three")
check("one two", b"\x1b@\x1b@X", "X")
check("one two", b"\x1bf\x1bt" + undo + left + redo, "two one")
check("one two", b"\x1bf\x1bd\x19\x1b\x7f", "one ")
check("one two", b"\x1bf\x1bd" + undo + b"\x1bb!", "!one two")
check("prefix alpha beta suffix", right + extend + b"C" + extend + b"C\x18nn\x1b<\x1bd\x18nw",
      "prefix beta suffix")
check("w" * 10000 + " _3", right + extend + b"DX", "X _3")

# Control and Control+Shift have their own bindings. In particular
# Ctrl+Left on a Markdown heading must leave its level alone.
check("## one two", b"\x1b[1;5F\x1b[1;5D!", "## one !two")
check("one two three", b"\x1b[1;5C\x1b[1;6CX", "oneX three")
check("one two three", b"\x1b[1;5F\x1b[1;6DX", "one two X")
check("one two", b"\x1b[3;5~X", "X two")
check("one two", b"\x1b[1;5F\x1b[127;5uX", "one X")
check("one\r\ntwo", b"\x06\x1b[1;2FX", "oX\r\ntwo")
check("one\r\ntwo", b"\x1b[4~\x1b[1;2HX", "X\r\ntwo")
check("one\r\ntwo", b"\x0e\x1b[1;6HX", "Xtwo")
check("one\r\ntwo", b"\x06\x1b[1;6FX", "oX")
check("one\r\ntwo", b"\x1b[1;5F\x1b[1;5HX", "Xone\r\ntwo")
check("(a (b c)) x", b"\x1b[1;7C!", "(a (b c))! x", suffix="scm")
check("(a (b c)) x", b"\x1b[1;7B\x1b[1;7A!", "!(a (b c)) x", suffix="scm")

text = "one\r\ntwo\r\n \t\r\n# Heading\r\nlast."
check(text, b"\x1b[1;5B\x1b[1;6AX", "X\r\n \t\r\n# Heading\r\nlast.")
check(text, down + extend + b"AX", "X\r\n \t\r\n# Heading\r\nlast.")
check(text, down + down + extend + b"BX", "one\r\ntwo\r\n \t\r\n# HeadingX")
check(text, b"\x1b>" + up + b"!", "one\r\ntwo\r\n \t\r\n# Heading\r\n!last.")
check(text, b"\x03,aX", "X\r\n \t\r\n# Heading\r\nlast.")
check("第一句。”第二句！第三句", b"\x03,.X", "X第二句！第三句")
check("第一句。”第二句！第三句", right + right + b"\x03,.X", "第一句。”X第三句")
check("Value 1.25. Next.", b"\x03,.X", "X Next.")
# Denial by the final hook must leave the buffer, cursor and prior copy intact.
log = check("one two", b"\x1b@\x03c" + cancel + right + b"\x1bd\x19", "oneone two",
            """(command-hook! 'after-command
                 (lambda (name path point)
                   (when (equal? name "kill-word") (error 'test "Reject cut"))))""")
assert b"Reject cut" in log

# Both directions see the same camel-case and acronym boundaries, even
# when the uppercase run straddles the word reader's page boundary.
sub, whole = b"\x1bxsubword-mode\r", b"\x1bxsuperword-mode\r"
fw, bw = b"\x1bf", b"\x1bb"
check("parseHTTPServer2Port", sub + b"\x152" + fw + b"!", "parseHTTP!Server2Port")
check("parseHTTPServer2Port", sub + b"\x1b>\x153" + bw + b"!", "parse!HTTPServer2Port")
check("getURL2Value", b"\x03\x17" + fw + b"\x1bd", "getValue", suffix="cpp")
check("oneTwo", sub + b"\x1bt", "Twoone")
check("getURL2Value", sub + fw + b"\x1bl", "geturl2Value")
check("fooBar", sub + b"\x1b@!", "!Bar")
check("élève\u0301ÀParis", sub + fw + b"!", "élève\u0301!ÀParis")
check("cafe\u0301Test", sub + b"\x1b>" + bw + b"!", "cafe\u0301!Test")
check("a" * 508 + "HTTPStatus", sub + fw * 2 + b"!", "a" * 508 + "HTTP!Status")
check("callFoo_bar", sub + whole + fw + b"!", "callFoo_bar!", suffix="c")
check("callFoo_bar", whole + sub + fw + b"!", "call!Foo_bar", suffix="c")
check("callFoo_bar", sub + b"\x150" + sub + fw + b"!", "callFoo!_bar", suffix="c")
check("list->vector xs", whole + fw + b"!", "list->vector! xs", suffix="scm")
check("string-join* xs", whole + b"\x1bd", " xs", suffix="rkt")
check("let foo_bar' = x", whole + fw * 2 + b"!", "let foo_bar'! = x", suffix="ml")
check("user_name", b"\x1bxglobal-superword-mode\r" + fw + b"!", "user_name!", suffix="py")
check("fooBar_baz", sub + b"\x1bxforward-symbol\r" + bw + b"!", "fooBar_!baz", suffix="cpp")
check("(call/cc)", b"\x1b>\x1bxbackward-symbol\r!", "(!call/cc)", suffix="scm")
check("testHTTPCode", sub + b"\x1bxupcase-dwim\r!", "TEST!HTTPCode")
check("A B C", b"\x18h\x1bxdowncase-dwim\r", "a b c")
check("one two", b"\x18h\x1bxcapitalize-dwim\r", "One Two")
check("camelCase", fw + b"!", "camel!Case",
      "(import (only (cf runtime) mode-default!)) (mode-default! 'markdown 'subword-mode #t)")
check("camelCase_two", fw + b"!", "camelCase_two!",
      """(import (only (cf runtime) set-default! mode-default!))
         (set-default! 'subword-mode #t)
         (mode-default! 'c 'superword-mode #t)""", suffix="c")
print("Word, paragraph, CJK selection, narrowing and rejected cut passed")
