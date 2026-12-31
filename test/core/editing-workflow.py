# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise editing via the PTY and assert both saved bytes and point.

A suffix character records the final insertion position. No Scheme test
profile, in-process command dispatch or mock text view is involved.
"""
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import cancel, editor, undo, redo


def mx(name):
    return b"\x1bx" + name.encode() + b"\r"


start, end, exchange = b"\x1b<", b"\x1b>", b"\x18\x18"
arg, mark, word, kill, yank = b"\x15", b"\x00", b"\x1bf", b"\x1bd", b"\x19"
forward, back, down, eol, delete = b"\x06", b"\x02", b"\x0e", b"\x05", b"\x04"
search, reverse = b"\x13", b"\x12"
switch, readonly = b"\x18b", b"\x18\x11"
source = "one two three\nnext line\n"

with TemporaryDirectory() as tmp:
    path = Path(tmp) / "modal.txt"
    with editor(path, "one two\nnext\n") as (send, check):
        send(mx("evil-mode"), b"Evil normal")
        send(b"Q", b"Unbound normal key")
        check(b"wxiT" + cancel, "one Two\nnext\n")
        check(b"ggyyjp", "one Two\nnext\none Two\n")
        check(b"dd", "one Two\nnext\n")
        check(b"u", "one Two\nnext\none Two\n")
        send(b"ggA!", b"[I]")
        send(b"\x1b", b"Evil normal")
        check(b"oNew" + cancel, "one Two!\nNew\nnext\none Two\n")
        send(mx("evil-mode"), b"Evil off")
        check(b"h", "one Two!\nNehw\nnext\none Two\n")
    with editor(path, "😀中文ab\r\ncd", "(import (cf runtime)) (set-default! 'evil-mode #t)") as (send, check):
        check(b"x", "中文ab\r\ncd")
        check(b"xx", "ab\r\ncd")
        check(b"GyyP", "ab\r\ncd\r\ncd")
        check(b"ggdw", "\r\ncd\r\ncd")
        check(b"dd", "cd\r\ncd")
        send(b"\x03W", b"Workbench")
        send(b"q", b"Cancelled")
        check(b"i!" + cancel, "!cd\r\ncd")
    with editor(path, "abc") as (send, check):
        send(mx("evil-mode"), b"Evil normal")
        send(switch + b"peer\r", b"New buffer")
        send(b"i", b"Evil insert")
        send(cancel + mx("evil-local-mode"), b"Evil off")
        check(switch + b"modal.txt\ri!" + cancel, "!abc")
    for keys, before, after in [
        (b"/one\rn", "one two one\none", "one two one\n@one"),
        (b"*n", "one two one\none", "one two one\n@one"),
        (b"#", "one two one\none", "one two one\n@one"),
        (b":%s/one/x/g\r", "one two one\none", "x two x\n@x"),
        (b"\x16jld", "abc\ndef", "@c\nf"),
        (b"\x16jlyp", "abc\ndef", "a@abbc\nddeef"),
        (b"d" + cancel, "abc\ndef", "@abc\ndef"),
        (b"cwX" + cancel + b"u", "one two", "@one two"),
        (b"2d2w", "one two three four five", "@five"),
        (b"wdi(", "(foo bar)", "(@)"),
        (b"dw.", "one two three", "@three"),
        (b"xx2u2\x12", "abcd", "@cd"),
        (b"qaxq2@a", "abcdef", "@def"),
        (b"qbiX" + cancel + b"qj@b", "abc\ndef", "Xabc\n@Xdef"),
    ]:
        with editor(path, before, "(import (cf runtime)) (set-default! 'evil-mode #t)") as (send, check):
            check(keys + b"i@" + cancel, after)
    print("Evil states, operators, search, substitution, registers, repeat and Unicode passed")

with TemporaryDirectory() as tmp:
    root = Path(tmp)
    text = root / "notes.txt"

    def edit(keys, expect, initial=source, suffix="txt"):
        with editor(root / ("sample." + suffix), initial) as (_, check):
            check(keys, expect)

    edit(arg + b"3" + forward + b"!", "one! two three\nnext line\n")
    edit(mx("3 forward-char") + b"!", "one! two three\nnext line\n")
    edit(arg + b"3\x1bxforward-char\r!", "one! two three\nnext line\n")
    edit(arg + b"3aa", "aaaa" + source)
    edit(arg + b"3\r!", "\n\n\n!" + source)
    edit(arg + arg + b"z", "z" * 16 + source)
    edit(b"\x1b3" + word + arg + b"-2" + word + b"!", "one !two three\nnext line\n")
    edit(arg + b"2" + cancel + b"z", "z" + source)
    edit(arg + b"100001" + forward + b"z", "z" + source)
    edit(b"\x18hZ", "Z")
    edit(b"abc" + undo, source)
    edit(mark + word + b"\x1bw" + exchange + b"Z", "Z two three\nnext line\n")
    edit(mark + forward * 2 + cancel + exchange + b"Z", "Ze two three\nnext line\n")
    edit(mark + word + cancel + arg + mark + b"!", "!" + source)
    region = forward + mark + forward * 2
    narrow, widen = b"\x18nn", b"\x18nw"
    edit(region + narrow + b"X" + widen, "aXde", "abcde")
    edit(region + narrow + cancel + b"X" + widen, "abcXde", "abcde")
    edit(region + narrow + widen + b"X", "aXde", "abcde")
    edit(region + exchange + narrow + widen + b"X", "aXde", "abcde")
    edit(region + narrow + back + widen + b"X", "aXcde", "abcde")
    edit(word + end + exchange + b"!", "one!")
    edit(forward + delete + b"!", "a\u0301!🇨🇳x", "a\u0301👨‍👩‍👧‍👦🇨🇳x")
    edit(forward * 2 + down + b"!", "你好abc\n1234!5678\n", "你好abc\n12345678\n")
    edit(forward + down + b"!", "\tX\n12345678!9", "\tX\n123456789")
    edit(forward * 3 + down * 2 + b"!", "abc\nx\nabc!d", "abc\nx\nabcd")
    edit(b"\x1bu\x1bc\x1bl", "HELLO_World-test", "hello_wORLD-TEST")
    edit(b"\t", " " * 8 + source)
    edit(b"\x11\t", "\t" + source)
    edit(b"\x11\x01", "\x01" + source)
    edit(b"\x11101", "A" + source)
    edit(arg + b"2\x11(", "((" + source)
    edit(eol + forward + b"!", "aa\r\n!bb\r\n", "aa\r\nbb\r\n")
    edit(kill * 2 + yank, source)
    edit(word * 2 + b"\x1b\x7f" * 2 + yank, source)
    edit(kill + b"\x0b" + yank, source)
    edit(kill + forward + back + kill + yank, " two three\nnext line\n")
    edit(arg + b"3" + delete + yank + forward + exchange + b"!", "!two three\nnext line\n")
    edit(b"\x0b\x0b" + yank, source)
    edit(search + b"two\r!", "one two! three\nnext line\n")
    edit(search + b"two\r" + forward + exchange + b"!", "!three\nnext line\n")
    edit(search + b"two\n!", "one ! three\nnext line\n")
    edit(search + b"two" + cancel + b"!", "!" + source)
    edit(search + b"twoZ" + cancel + b"\r!", "one two! three\nnext line\n")
    edit(search + b"twoZ\r!", "one two! three\nnext line\n")
    edit(end + reverse + b"two\r!", "one !two three\nnext line\n")
    edit(search + b"two" + search + b"\r!", "Two two!", "Two two")
    edit(search + b"TWO\r!", "two TWO!", "two TWO")
    edit(search + b"two" + search * 2 + b"\r!", "one two! three\nnext line\n")
    edit(search + b"\rtwo\r!", "one two! three\nnext line\n")
    edit(end + reverse + b"\rtwo\r!", "one !two three\nnext line\n")
    edit(search + b"\rtwoZ\r!", "!" + source)
    edit(search + b"\rtwo" + cancel + b"!", "!" + source)
    edit(mx("search-forward") + b"TWO\r!", "one two! three\nnext line\n")
    edit(end + mx("search-backward") + b"TWO\r!", "one !two three\nnext line\n")
    print("Counts, marks, Unicode navigation, kill ring, incremental search and undo passed")

    # GNU Emacs 31.1 -Q with the same three kills. Workbench keeps a
    # filterable M-y, so select the same replacement explicitly there.
    def clip(value):
        return b"\x1b[200~" + value.encode() + b"\x1b[201~" + undo

    clips = clip("one") + clip("two") + clip("three")
    pick = b"\x1by"
    pop = mx("yank-pop")
    for mode in ("txt", "org"):
        for count, expected in ((b"", "three?!"), (arg, "?three!"), (arg + b"2", "two?!"),
                                (arg + b"0", "one?!"), (arg + b"-1", "two?!"),
                                (arg + b"-2", "three?!"), (arg + b"4", "three?!")):
            edit(clips + count + yank + b"?", expected, "!", mode)
        before = clips + arg + yank
        edit(before + pick + b"two\r?", "?two!", "!", mode)
        edit(before + pick + b"two\r" + undo + b"?", "?three!", "!", mode)
        edit(before + pick + b"two\r" + exchange + b"?", "?!", "!", mode)
        edit(before + pick + cancel + b"?", "?three!", "!", mode)
        edit(before + pop + pop + b"?", "?one!", "!", mode)
        edit(clips + yank + arg + b"-1" + pick + b"?", "one?!", "!", mode)
        edit(clips + arg + b"2" + yank + arg + b"2" + yank, "twoone!", "!", mode)
    edit(clip("中文😀") + clip("A") + arg + yank + pick + "中文\r?".encode(), "?中文😀!", "!")
    edit(clips + yank + pop + undo + b"?", "three?!", "!")
    edit(clips + yank + pop + pop + pop, "three!", "!")
    edit(clips + yank + back + forward + pop + b"two\r?", "threetwo?!", "!")
    edit(clips + yank + mx("yank-from-kill-ring") + b"two\r?", "threetwo?!", "!")
    edit(clips + yank + pick + b"x\x17two\r?", "two?!", "!")
    edit(clips + mark + forward + arg + yank + pick + b"one\r?", "?one!", "x!")
    print("Text and Org yank counts, ring rotation, replacement direction, marks and undo passed")

    many = "foo Foo FOO food foo\nnext\n"
    replace = mx("replace-string")
    query = b"\x1b%foo\rbar\r"
    edit(replace + b"foo\rbar\r!", "bar Bar BAR bard bar!\nnext\n", many)
    edit(replace + b"FOO\r\r!", "foo Foo ! food foo\nnext\n", many)
    edit(mark + forward * 8 + replace + b"foo\rX\r!", "X X! FOO food foo\nnext\n", many)
    edit(mark + forward * 8 + query + b"n!", "foo Bar FOO food foo\nnext\n", many)
    edit(query + b"yn!", "bar Foo BAR bard bar\nnext\n", many)
    edit(query + b" n.", "bar Foo BAR food foo\nnext\n", many)
    edit(query + b"ynq!", "bar Foo FOO! food foo\nnext\n", many)
    edit(query + b"y" + cancel, "bar Foo FOO food foo\nnext\n", many)
    edit(query + b"y!" + undo, "bar Foo FOO food foo\nnext\n", many)
    edit(query + b"!" + undo, many, many)
    edit(replace + b"aa\raaa\r", "aaaaaaa", "aaaaa")
    edit(mx("query-replace") + "你好\r早上好\r!".encode(), "早上好 👨‍👧 早上好", "你好 👨‍👧 你好")
    edit(replace + b"12345\rabc\r", "x" * 8190 + "abc", "x" * 8190 + "12345")
    edit(mark + word + narrow + replace + b"foo\rbar\r" + widen, "bar foo", "foo foo")
    with editor(text, many) as (send, check):
        other = root / "other.txt"
        other.write_text("foo")
        send(b"\x18\x06other.txt\r" + end + replace + b"foo\rnew\r", b"Replaced 0 occurrences")
        check(start + replace + b"foo\rnew\r", "new", other)
        check(switch + b"\r", many)
        check(switch + b"other.txt\r" + undo, "foo", other)
    print("Forward, reverse and query replacement, case, region, cancellation and undo passed")

    other.write_text("two")
    with editor(text, "one") as (send, check):
        check(b"A", "Aone")
        check(b"\x18\x06other.txt\rB", "Btwo", other)
        check(switch + b"notes.txt\r" + undo, "one")
        check(switch + b"other.txt\r!", "B!two", other)
        check(switch + b"notes.txt\r" + redo, "Aone")
        send(redo, b"nothing to redo")
        check(switch + b"other.txt\r" + arg + b"2" + undo, "two", other)
        check(arg + b"2" + mx("undo-redo"), "B!two", other)
        check(switch + b"notes.txt\r" + mx("undo-only"), "one")
        check(switch + b"other.txt\r" + b"\x03,z", "Btwo", other)
        check(switch + b"notes.txt\r" + b"\x03,Z", "one")
        check(switch + b"other.txt\r", "B!two", other)
    print("Buffer undo, independent redo, numeric prefixes and workspace history passed")

    edit(b"(\r\tcode", "(\n code\n )", "", "scm")
    edit(eol + b"\r", "(define (foo x)\n  ", "(define (foo x)", "scm")
    edit(eol + b"\r", "(foo bar\n     ", "(foo bar", "scm")
    edit(down + b"\t\t", "if ok:\n    pass\n", "if ok:\npass\n", "py")
    edit(down + b"\t", "(\n    a\n)", "(\n   a\n)", "py")
    edit(eol + b"{\rreturn 0;\r}", "int main() {\n  return 0;\n  \n}", "int main() ", "cpp")
    edit(forward + b")!", "()!", "()", "c")
    edit(b"(\x7f", "", "", "c")
    edit(mark + word + b"(", "(one) two", "one two", "c")
    edit(b"\x1b[200~(\x1b[201~", "(", "", "c")
    edit(mx("electric-pair-mode") + b"(", "(", "", "c")
    profile = """(import (cf extensions))
(set-default! 'ns-option-modifier 'none)
(mode-hook! 'cpp (lambda (path) (set-local! 'electric-pair-mode #f)))
"""
    with editor(root / "hook.cpp", "", extra=profile) as (_, check):
        check(b"(", "(")
    with editor(root / "other.c", "", extra=profile) as (_, check):
        check(b"(", "()")
    edit(down + b"\t", "int main() {\r\n  return 0;\r\n}\r\n",
         "int main() {\r\nreturn 0;\r\n}\r\n", "c")
    print("Mode indentation, pairing, skipping existing closers and literal paste passed")

    org = "* Alpha\nbody\n** Beta\nsub\n* Next\nrest\n"
    edit(b"\t" + eol + forward * 2 + b"!", org.replace("* Next", "!* Next"), org, "org")
    edit(b"\t" + eol + delete, org, org, "org")
    edit(b"\t" + forward * 3 + b"X\x01" + down + b"!",
         org.replace("Alpha", "AXlpha").replace("* Next", "!* Next"), org, "org")
    edit(b"\t" + forward * 3 + b"X" + undo + b"\x01" + down + b"!", org.replace("* Next", "!* Next"), org, "org")
    # Identical adjacent letters cannot be positioned by a textual diff.
    for history in (undo, undo + b"\x1b\x1f"):
        titles = "* aaaa\nbody\n* Peer\n"
        expected = titles if history == undo else titles.replace("aaaa", "aaaaaa")
        edit(b"\t" + forward * 3 + b"aa" + history + b"\x01" + down + b"!",
             expected.replace("* Peer", "!* Peer"), titles, "org")
    edit(b"(" + b"\x06\x02)x" + undo, "()", "", "cpp")
    edit(forward + b"\r!", org.replace("* Alpha\n", "* Alpha\n!\n"), org, "org")
    edit(forward + b"\x1b\r!", org.replace("* Alpha\n", "* Alpha\n* !\n"), org, "org")
    for heading in (forward + b"\x1b\r", eol + mx("org-insert-heading")):
        edit(b"\t" + heading + b"\x01" + down * 3 + b"!",
             org.replace("* Alpha\n", "* Alpha\n* \n").replace("sub\n", "!sub\n"), org, "org")
    edit(b"\t" + down + b"\x1bb!", org.replace("sub\n", "sub!\n"), org, "org")
    edit(b"\t\x0b", "\n* Next\nrest\n", org, "org")
    edit(b"\t\x0b" + yank, org, org, "org")
    edit(b"\t\x03\x0e!", org.replace("* Next", "!* Next"), org, "org")
    edit(b"\x03\x0e\x03\x15!", "!" + org, org, "org")
    edit(b"\x03\x06!", org.replace("* Next", "!* Next"), org, "org")
    edit(b"\t" + search + b"sub" + cancel + down + b"!", org.replace("* Next", "!* Next"), org, "org")
    edit(b"\t" + search + b"sub\r!", org.replace("sub", "sub!"), org, "org")
    edit(b"\x03\x14" * 3, org, org, "org")
    literal = "#+begin_src text\n* literal\nbody\n#+end_src\n* Head\n"
    edit(down + b"\t", literal, literal, "org")
    edit(down + eol + b"\r", "* H\n  - task\n    ", "* H\n  - task", "org")
    edit(down + eol + b"\x1b\r", "* H\n  - [X] done\n  - ", "* H\n  - [X] done", "org")
    edit(down + eol + b"\x1b\r", "* H\n1. first\n2. \n3. next\n", "* H\n1. first\n2. next\n", "org")
    edit(down + forward * 4 + b"\x1b\r", "* H\r\n- it\r\n- em\r\n", "* H\r\n- item\r\n", "org")
    edit(mx("org-table-align"), "| 甲 |  值 |\n|  1 | 123 |\n", "| 甲|值|\n|1|123|\n", "org")
    edit(forward * 2 + b"\r!", "| a | b |\n| ! |   |\n|---+---|\n| c | d |\n",
         "| a | b |\n|---+---|\n| c | d |\n", "org")
    edit(forward * 6 + b"\r!", "| a | b |\n|   | ! |\n", "| a | b |", "org")
    edit(forward * 2 + b"\x1b\r", "| n       | value |\n| ame aaa |   123 |\n",
         "|name|value|\n|aaa|123|\n", "org")
    edit(forward * 2 + b"\r", "| 甲 | 乙 |\r\n|    |    |\r\n", "|甲|乙|\r\n", "org")
    edit(forward * 2 + b"\x1b\r" + undo, "|name|value|\r\n", "|name|value|\r\n", "org")
    edit(down + forward * 2 + b"\r", "#+begin_src text\n  |a\n  b|cd|\n#+end_src\n",
         "#+begin_src text\n|ab|cd|\n#+end_src\n", "org")
    print("Org fold boundaries, heading movement, search, TODO, list and table editing passed")

    patch = "--- a/a\n+++ b/a\n@@ -1 +1 @@\n-a\n+b\n--- a/b\n+++ b/b\n@@ -2 +2 @@\n-c\n+d\n"
    edit(b"\x1bn\x1bn\x1bp!", patch.replace("@@ -1", "!@@ -1"), patch, "diff")
    edit(b"\x1bn\x1bN!", patch.replace("--- a/b", "!--- a/b"), patch, "diff")
    with editor(text, source) as (send, check):
        send(readonly, b"Buffer is read-only")
        send(b"a", b"Buffer is read-only")
        send(cancel + delete, b"Buffer is read-only")
        send(readonly, b"Buffer is writable")
        check(b"z", "z" + source)
        send(readonly, b"Buffer is read-only")
        send(undo, b"Buffer is read-only")
        send(readonly, b"Buffer is writable")
        check(undo, source)
        send(switch + b"preview\r", b"New buffer: preview")
        send(mx("special-mode"), b"Major mode: special")
        send(b"X", b"Buffer is read-only")
        send(b"q", b"Previous buffer")
        check(b"q", "q" + source)
    print("Diff navigation, read-only edits and undo, special-mode q and buffer isolation passed")
    # Replayed against GNU Emacs 31.1 -Q: M-z kills through the Nth
    # occurrence (case folded for a lowercase character), C-u C-y leaves
    # point before the text, and C-w in I-search adds the word at point.
    edit(b"\x1bzt", "wo three\nnext line\n")
    edit(b"\x1b2\x1bzt", "hree\nnext line\n")
    edit(b"\x1bzT!", "!" + source)
    edit(end + b"\x1b-\x1bzn!", "one two three\nnext li!")
    edit(b"\x1bd\x15\x19!", "!one two three\nnext line\n")
    edit(b"\x1bd\x15\x19" + exchange + b"!", "! two three\nnext line\n")
    edit(search + b"\x17\r!", "one! two three\nnext line\n")
    edit(search + b"t\x17\r!", "one two! three\nnext line\n")
    edit(search + b"\x17\x17\r!", "one !two three\nnext line\n")
    edit(b"\x1b\x13\x17\x17\r!", "one !two three\nnext line\n")
    edit(b"\x1bd\x06\x1bd\x152\x19!", " one! three\nnext line\n")
    edit(b"a\x18z!", "aa!" + source)
    edit(b"a\x153\x18z!", "aaaa!" + source)
    edit(b"\x0b\x0b\x18z\x18z", "")
    edit(forward * 2 + b"\x1b\\!", "a!b", "a   b")
    edit(forward * 2 + b"\x1b-\x1b\\!", "a!  b", "a   b")
    # M-/ is dabbrev-expand outside source buffers: nearest earlier word
    # first, repeated M-/ cycles, then later words. One undo restores.
    edit(end + b"\x1b/!", "foobar\nfoobar!", "foobar\nfo")
    edit(end + b"\x1b/\x1b/!", "food foobar\nfood!", "food foobar\nfo")
    edit(eol + b"\x1b/!", "foobar!\nfoobar", "fo\nfoobar")
    edit(end + b"\x1b/" + undo + b"!", "foobar\nfo!", "foobar\nfo")
    edit(forward + b"\x1b\x0f!", "a!\n b", "ab")
    edit(b"\x1bh\x17", "\nc\n", "a\nb\n\nc\n")
    edit(down * 2 + b"\x1bh\x17", "a\n\nd\n", "a\n\nb\nc\n\nd\n")
    print("zap-to-char, C-u C-y, C-u N C-y, I-search C-w, C-x z and delete-horizontal-space, M-/, C-M-o and M-h matched GNU")

with TemporaryDirectory() as tmp:
    path = Path(tmp) / "keys.txt"
    def exercise(keys, before, after):
        with editor(path, before) as (send, check):
            check(keys, after)
    exercise(b"\x0e\x1b[F!\x1b[H?", "a\nbc\nd", "a\n?bc!\nd")
    exercise(b"\x1b[1;5F!\x1b[1;5H?", "a\nbc\nd", "?a\nbc\nd!")
    exercise(b"\x0e\x1b[1;2F\x17", "a\nbc\nd", "a\n\nd")
    exercise(b"\x0e\x1b[1;6F\x17", "a\nbc\nd", "a\n")
    exercise(b"\x1bgc3\r!", "a中d", "a中!d")
    exercise(b"\x158\x1bgc!", "abcdefghi","abcdefg!hi")
    exercise(b"\x188\rU+1F600\r", "abc","😀abc")
    exercise(b"\x18h\x152\x18\t","a\n\n b\n","  a\n\n   b\n")
    exercise(b"\x18h\x1b-2\x18\t","  a\n\n b\n","a\n\nb\n")
    exercise(b"\x18]!", "a\n\f\nb", "a\n\f!\nb")
    exercise(b"\x18]a\x18]b\x18[c", "a\n\f\nb\n\f\nc", "a\n\fa\nb\n\fcb\nc")
    exercise(b"\x18\x10\x17", "a\n\f\nb", "\f\nb")
    exercise(b"\x18np\x1b>!\x18nw", "a\n\f\nb", "a\n!\f\nb")
    exercise(b"\x0c\x0c\x0c!", "a\nb\nc", "!a\nb\nc")
    other = path.with_name("other.txt")
    other.write_text("peer")
    with editor(path, "abc") as (send, check):
        send(b"\x184fother.txt\r", b"Visited in other window")
        check(b"!", "!peer", other)
        check(b"\x18o\x18xiother.txt\r", "!peerabc")
    with editor(path, "abc") as (send, check):
        send(b"\x184rother.txt\r", b"Visited read-only")
        send(b"\x18\x11", b"Buffer is writable")
        check(b"?", "?!peer", other)
    with editor(path, "abc") as (send, check):
        send(b"\x18h\x15\x1b|tr a-z A-Z\r", b"Inserted 3 characters")
        check(b"", "ABC")
    exercise(b"\x1bg\t2\r!", "abc", "ab!c")
    exercise(b"\x1b(!", "abc", "(!)abc")
    exercise(b"\x18h\x1b(!", "abc", "(!abc)")
    exercise(b"\x1b2\x1b(!", "one two three", "(!one two) three")
    exercise(b"\x1bd\x06\x1b\x17\x1bd\x19", "one two three", " onetwo three")
    for keys in (b"\x184d.\r", b"\x184\n"):
        with editor(path, "abc") as (send, check):
            send(keys, b"Dired   ")
            check(b"\x18O!", "!abc")
    print("GNU region, viewport, page, Unicode and other-window keys passed")
