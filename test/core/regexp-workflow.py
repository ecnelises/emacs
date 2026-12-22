# SPDX-License-Identifier: GPL-3.0-or-later
"""The same Emacs-style search in the static and POSIX builds."""
from pathlib import Path
from tempfile import TemporaryDirectory
from editor_pty import editor, undo, cancel


def mx(name):
    return b"\x1bx" + name.encode() + b"\r"


forward, back = b"\x1b\x13", b"\x1b\x12"
first, last = b"\x1b<", b"\x1b>"
replace = mx("replace-regexp")
query = b"\x1b[37;8u"
with TemporaryDirectory() as tmp:
    path = Path(tmp) / "a.txt"

    def edit(before, keys, after):
        with editor(path, before) as (_, check):
            check(keys, after)

    edit("中文 a123 c9", forward + b"[a-z][0-9]+\r!", "中文 a123! c9")
    edit("中a12 b3", last + back + b"[a-z][0-9]+\r!", "中a12 !b3")
    edit("🙈(a) a", forward + b"(a)\n!", "🙈! a")
    edit("a12 b34", forward + b"[0-9]+" + b"\x13\r!", "a12 b34!")
    edit("ab\ncd\nef", forward + b"^" + b"\x13\r!", "ab\n!cd\nef")
    edit("ab\ncd\nef", b"\x06" + forward + b"^\r!", "ab\n!cd\nef")
    edit("aX\naY\n", last + mx("re-search-backward") + b"a.\r!", "aX\n!aY\n")
    edit("xyz", forward + b"[" + cancel + cancel + b"!", "!xyz")
    edit("abc 234", mx("re-search-forward") + b"abc\\|[0-9]+\r!", "abc! 234")
    edit("ab a b", forward + b"\\<a\\>\r!", "ab a! b")
    edit("猫🐾3 A22", replace + b"\\(.\\)\\([0-9]+\\)\r\\2-\\1\r", "猫3-🐾 22-A")
    edit("foo foo foo", query + b"foo\rbar\ryn!", "bar foo bar")
    edit("x1 x2 x3", query + b"x\\([0-9]\\)\r\\1-\\&\ry!", "1-x1 2-x2 3-x3")
    edit("ab\ncd\n", replace + b"^\r>\r", ">ab\n>cd\n>")
    edit("ab\ncd\n", query + b"$\r!\ryn.", "ab!\ncd\n!")
    edit("a a a", b"\x00\x06\x06\x06" + replace + b"a\rA\r", "A A a")
    edit("foo FOO Foo", replace + b"foo\rbar\r", "bar BAR Bar")
    edit("ab\ncd\n", replace + b"^.\r\\#\r", "0b\n1d\n")
    with editor(path, "abc1 xyz2") as (send, check):
        send(replace + b"[\r!\r", b"Invalid regular expression")
        check(replace + b"[0-9]\r#\r", "abc# xyz#")
        check(undo, "abc1 xyz2")

    occur, finish, abort = b"\x1bso", b"\x03\x03", b"\x03\x0b"
    with editor(path, "one 1\ntwo\none 2\n") as (send, check):
        send(occur + b"one\r", b"2 matching lines")
        check(b"n\r!", "one 1\ntwo\n!one 2\n")
    with editor(path, "foo1\r\nskip\r\nfoo2\r\n") as (send, check):
        send(occur + b"foo\r", b"2 matching lines")
        send(b"e", b"Edit line text")
        send(replace + b"foo\rbar\r" + finish, b"Updated 2 lines in 1 buffer")
        check(b"", "bar1\r\nskip\r\nbar2\r\n")
        check(undo, "foo1\r\nskip\r\nfoo2\r\n")
    with editor(path, "foo\nfoo\n") as (send, check):
        send(occur + b"foo\re\x01!" + finish, b"Keep the original prefixes")
        send(abort, b"Occur closed")
        check(b"!", "!foo\nfoo\n")
    with editor(path, "foo\n") as (send, check):
        other=path.with_name("b.txt")
        other.write_text("foo here\n")
        send(b"\x18\x06" + bytes(other) + b"\r" + mx("multi-occur") + b"foo\r", b"2 matching lines")
        send(b"e" + replace + b"foo\rbar\r" + finish, b"Updated 2 lines in 2 buffers")
        send(b"\x18s!", b"Saved 2 buffers")
        assert other.read_text()=="bar here\n" and path.read_text()=="bar\n"
        send(undo+b"\x18s!",b"Saved 2 buffers")
        assert other.read_text()=="foo here\n" and path.read_text()=="foo\n"
