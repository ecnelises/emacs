# SPDX-License-Identifier: GPL-3.0-or-later
"""Physical TAB, live faces and point/revision tracking in a real PTY."""
from pathlib import Path
import re
from tempfile import TemporaryDirectory

from editor_pty import editor, undo, redo, cancel


def evaluate(form, expected):
    send(b"\x03z:", b"Eval Scheme")
    return send(form.replace("\n", " ").encode() + b"\r", expected)


with TemporaryDirectory() as tmp:
    root = Path(tmp)
    color = b"\x1b[38;5;161mint"
    toggle = b"\x03;s"
    source = "int value = 42;\n" * 4096
    assert len(source) == 65536
    with editor(root / "threshold.cpp", source) as (send, check):
        assert color in send(b" ", b"  1:2  ")
        send(b"\x03li", b"Scheme viewport")
        assert color not in send(toggle, b"Syntax colors off")
        assert color in send(toggle, b"Syntax colors on")
        check(undo, source)
        assert color in send(b"\x1b>", b"  4097:1  ")
    # The viewport lexer must keep C++ calls colored inside function
    # bodies, including qualified names and explicit template arguments.
    source = ("namespace sample {\n" + "// filler\n" * 7200
              + "void Writer::emit() {\n  ns::combine(table.find(x), ptr->read<Vec<int>>());\n}\n}\n")
    with editor(root / "calls.cpp", source, COLORTERM="truecolor") as (send, check):
        frame = send(b"\x1b>", b"7206:1")
        for name in (b"emit", b"combine"):
            assert b"\x1b[38;2;71;117;0m" + name in frame, name
        for name in (b"find", b"read"):
            assert b"\x1b[38;2;31;115;41m" + name in frame, name
        dark = send(b"\x03;T", b"Theme lacold-rainbow-dark")
        assert b"\x1b[38;2;167;204;105mcombine" in dark
        assert b"\x1b[38;2;138;201;144mread" in dark
    # Walk into a comment starting thousands of lines above the visible
    # group, remove the opener, then undo across the cached checkpoints.
    source = "/* 😀\n" + "ignored content\n" * 5000 + "int inside;\n*/\nint outside;\n"
    with editor(root / "distant.cpp", source) as (send, check):
        def tail():
            return send(b"\x1b>", b"  5005:1  ")

        frame = tail()
        assert b"int inside;" in frame and frame.count(color) == 1
        check(b"\x1b<\x04", source[1:])
        assert tail().count(color) == 2
        check(undo, source)
        frame = tail()
        assert b"int inside;" in frame and frame.count(color) == 1
    source = "x" * 1000000 + "\nint after = 42;\n"
    with editor(root / "one-long-row.cpp", source) as (send, check):
        send(b"\x03li", b"cpp   Scheme viewport   Narrow to 512K characters")
        send(toggle, b"Syntax colors off")
        assert color in send(toggle, b"Syntax colors on")
        check(b"\x0e ", source.replace("\nint", "\n int"))
    print("Source colors survive threshold crossings, distant block edits, undo and long lines")

    path = root / "daily.org"
    outline = "* One\ntext\n** Two\nbody\n*** Three\n  nested\n"
    with editor(path, outline, greeting=b"\x1b[?1049h") as (send, check):
        frame = re.sub(rb"\x1b\[[0-9;]*m", b"", send(b"", b"C-x C-s save"))
        assert b"  * Two" in frame and b"    * Three" in frame and b"**" not in frame
        assert b"    body" in frame and b"        nested" in frame
        check(b"\x0e\x0e\x0e\x05!", outline.replace("body", "body!"))
        check(undo, outline)
    with editor(path, "#+STARTUP: noindent\n" + outline, greeting=b"\x1b[?1049h") as (send, check):
        frame = send(b"", b"C-x C-s save")
        assert b"*** Three" in frame and b"\x1b[2Kbody" in frame
    startup = "#+STARTUP: show2levels\r\n* One\r\nbody\r\n** Two\r\n*** Three\r\nend"
    with editor(path, startup) as (send, check):
        first = send(b"\x03;s", b"Syntax colors off")
        assert b"  * Two" in first and b"Three" not in first and b"body" not in first
        assert b"Three" in send(b"\x15\x15\x15\t", b"All text visible")
        restored = send(b"\x15\x15\t", b"Startup visibility restored")
        assert b"  * Two" in restored and b"Three" not in restored
        assert b"Three" in send(b"\x153\x1b[Z", b"Headings through level 3")
        send(b"\x05 fold\x1bxorg-cycle-set-startup-visibility\r", b"Startup visibility restored")
        send(b"\x03\x03", b"Major mode: org")
        check(undo, startup)
    with editor(path, "#+startup: showall hideblocks\n#+begin_example\nsecret\n#+end_example\n") as (send, check):
        assert b"secret" in send(b"\x0e\t", b"Block or drawer expanded")
        send(b"\t", b"Block or drawer folded")
    numbered = "#+STARTUP: indent num\r\n* A\r\ntext\r\n** Child\r\nbody\r\n* B"
    with editor(path, numbered) as (send, check):
        frame = send(b"\x03;s", b"Syntax colors off")
        assert b"* 1 A" in frame and b"  * 1.1 Child" in frame and b"* 2 B" in frame
        check(b"\x0e\x0e\x0e\x05!", numbered.replace("Child", "Child!"))
        check(undo, numbered)
        frame = send(b"\x1bxorg-num-mode\r", b"Org numbering off")
        assert b"  * Child" in frame and b"    body" in frame
        frame = send(b"\x1bxorg-indent-mode\r", b"Org indentation off")
        assert b"** Child" in frame and b"    body" not in frame
        send(b"\x1bxorg-mode-restart\r", b"Major mode: org")
        check(b"\x1b<\x0e\x05!", numbered.replace("* A", "* A!"))
    projected = ("#+STARTUP: descriptivelinks entitiespretty customtime shrink\n* A\n"
                 "[[file:hello][世界]] and \\alpha \\beta \\to <2026-12-22 Tue 10:20>\n"
                 "| <4>   | data |\n| ABCDE | long |\n| 项目讨论 | x |\n"
                 "#+begin_example\n\\alpha\n#+end_example\n")
    with editor(path, projected) as (send, check):
        frame = send(b"\x03;s", b"Syntax colors off").decode()
        assert "世界 and α β → <12/22/26 Tue 10:20>" in frame and "| 项目…| x |" in frame
        assert "\\alpha" in frame and "file:hello" not in frame
        frame = send(b"\x0e\x0e", b"3:1")
        # Revealing the literal Org link can put Show Paren on its
        # outside brackets even with syntax colors disabled.
        assert b"[[file:hello]" in re.sub(rb"\x1b\[[0-9;]*m", b"", frame)
        assert re.search(rb"\x1b\[48;5;\d+m\[", frame)
        check(b"\x05!", projected.replace("10:20>", "10:20>!"))
        check(undo, projected)
        send(b"\x1b<", b"1:1")
        assert b"[[file:hello]" in send(b"\x1bxorg-toggle-link-display\r", b"Descriptive links off")
        assert b"\\beta" in send(b"\x1bxorg-toggle-pretty-entities\r", b"Pretty entities off")
        assert b"2026-12-22" in send(b"\x1bxorg-toggle-timestamp-overlays\r", b"Custom timestamps off")
        check(b"", projected)
    tables = ("#+STARTUP: align\r\n|名|Count|\r\n|--+--|\r\n|a|1|\r\n|wide|22|\r\n"
              "#+begin_example\r\n|raw|1|\r\n#+end_example\r\n|x|4|")
    aligned = ("#+STARTUP: align\r\n| 名   | Count |\r\n|------+-------|\r\n"
               "| a    |     1 |\r\n| wide |    22 |\r\n"
               "#+begin_example\r\n|raw|1|\r\n#+end_example\r\n| x | 4 |")
    with editor(path, tables) as (send, check):
        assert path.read_bytes() == tables.encode()
        check(b"", aligned)
        check(undo, tables)
    literal = tables.replace(": align", ": align noalign")
    with editor(path, literal, "(import (cf extensions)) (set-default! 'org-startup-align-all-tables #t)") as (send, check):
        check(b"", literal)
    source = "* Header😀\r\nbody\r\n** Child\r\nchild text\r\n* Next\r\n"
    with editor(path, source) as (send, check):
        send(b"\x18=", b"U+002A")
        evaluate("""(set-local! 'mode-line-format '(modified buffer "PROJECT" mode position))""",
                 b"--   daily.org   PROJECT   org   1:1")
        evaluate("(set-local! 'mode-line-format '(invalid))", b"Invalid value for mode-line-format")
        assert b"PROJECT" in send(b"\x06", b"1:2")
        send(b"\x02", b"1:1")
        evaluate("(set-local! 'mode-line-format 'auto)", b" Chez ")
        send(b"\x08k\t", b"*Help*")
        page = send(b"q", b"Cancelled")
        assert b"org-cycle" in page
        rolled = send(b"\t", b"Subtree folded")
        assert "…".encode() in rolled and b"* Next" in rolled and b"Child" not in rolled
        children = send(b"\t", b"Showing children")
        assert b"body" in children and b" * Child" in children and b"child text" not in children
        assert b"child text" in send(b"\t", b"Subtree expanded")
        send(b"\x1b[Z", b"Org overview")
        send(b"\x1b[Z", b"All headings")
        send(b"\x1b[Z", b"All text visible")
        send(b"\t", b"Subtree folded")
        check(b"\x0e!", source.replace("* Next", "!* Next"))
        check(undo, source)
        # A search may move point inside a hidden subtree. It must
        # reveal the match without adding an undo step or editing bytes.
        revealed = send(b"\x1b<\x13child text\n", b"Match 1/1")
        assert b"\x1b[7mchild text" in revealed
        assert path.read_bytes() == source.encode()
        send(cancel + b"\x1bxorg-show-all\r", b"All text visible")
        send(b"\x18\x13", b"Saved")
    with editor(path, "*\n** child\nbody\n* second\nmore") as (send, check):
        folded = send(b"\x1b[Z", b"Org overview")
        assert b"* second" in folded and b"child" not in folded
        check(b"\x0e!", "*\n** child\nbody\n!* second\nmore")
    with editor(path, "* Header\nbody\n* Next\n") as (send, check):
        send(b"\t", b"Subtree folded")
        check(b"\x04\x0e!", " Header\n!body\n* Next\n")
    with editor(path, "* Header\nbody\n* Next\n") as (send, check):
        send(b"\t", b"Subtree folded")
        send(b"\x18\x17plain.txt\r", b"Saved")
        check(b"\x0e!", "* Header\n!body\n* Next\n", root / "plain.txt")
        assert path.read_bytes() == b"* Header\nbody\n* Next\n"
    with editor(path, "| a|b |\n") as (send, check):
        check(b"\t", "| a | b |\n")
        check(b"\x1b[Z", "| a | b |\n")
        check(undo, "| a|b |\n")
    print("Org TAB, global overview, navigation, search, table and CRLF passed")
    toggle = b"\x03;s"
    fixture = ("#+Title: 日程📖\n#+STARTUP: literallinks noindent\n* TODO 新建 [#A] :group:项目:\n"
               "** Two\n*** Three\n**** Four\n:PROPERTIES:\n:ID: ABC\n:END:\n"
               "中文*加粗* /italic/ _line_ +strike+ ~code~ =mono= [[file:abc][link]]\n"
               "  - [X] Mark [1/2]\nDEADLINE: <2026-12-20 Sun>\n"
               "#+begin_example\n* pseudo *no*\n#+end_example\n"
               "***** Five\n****** Six\n******* Seven\n******** Eight\n").replace("\n", "\r\n")
    with editor(path, fixture, size=(23, 132)) as (send, check):
        plain = send(toggle, b"Syntax colors off")
        assert b"* TODO " in plain and b"\x1b[38;5;" not in plain
        frame = send(toggle, b"Syntax colors on")
        for index, fragment in (
            (61, "日程📖"), (61, "* "), (24, "** Two"), (97, "*** Three"),
            (130, "**** Four"), (161, "***** Five"), (64, "****** Six"),
            (67, "******* Seven"), (131, "******** Eight"), (97, "#+Title:"),
            (67, ":PROPERTIES:"), (24, ":ID:"), (67, ":END:"),
            (131, "TODO"), (130, "[#A]"), (64, "[X]"), (130, "DEADLINE:"),
        ):
            assert f"\x1b[1m\x1b[38;5;{index}m{fragment}".encode() in frame, fragment
        for fragment in ("38;5;161m:group:项目:", "38;5;64mABC", "1m*加粗*",
                         "3m/italic/", "4m_line_", "9m+strike+", "38;5;64m~code~",
                         "38;5;130m=mono=", "4m\x1b[38;5;61m[[file:abc][link]]",
                         "38;5;67m[1/2]", "38;5;97m<2026-12-20 Sun>",
                         "38;5;24m* pseudo *no*"):
            assert f"\x1b[{fragment}\x1b[0m".encode() in frame, fragment
        changed = evaluate("(define-face! 'org-tag 'teal 'italic)", b"=> org-tag")
        assert "\x1b[3m\x1b[38;5;24m:group:项目:".encode() in changed
        dark = send(b"\x03;T", b"Theme lacold-rainbow-dark")
        assert b"\x1b[1m\x1b[38;5;80m** Two" in dark
        check(b"", fixture)
    with editor(path, "#+begin_example\n** Child\n#+end_example\n") as (send, check):
        # A change on a preceding line invalidates the cached lexical state.
        assert b"\x1b[1m\x1b[38;5;24m * Child" in send(b"!", b"1:2")
        restored = send(undo, b"1:1")
        assert b"\x1b[38;5;24m** Child" in restored and b"\x1b[1m\x1b[38;5;24m** Child" not in restored
    with editor(path, "#+BEGIN_SRC python :results silent\nprint('Hi') # *not emphasis*\n"
                      "#+END_SRC\n*real* 2*3*4 snake_case_more \\*escaped* *unfinished\n"
                      ":PROPERTIES:\n** Still visible\n") as (send, check):
        send(toggle, b"Syntax colors off")
        frame = send(toggle, b"Syntax colors on")
        assert b"\x1b[38;5;94m'Hi'" in frame and b"# *not emphasis*" in frame
        assert b"2*3*4 snake_case_more \\*escaped* *unfinished" in frame
        assert b"\x1b[1m\x1b[38;5;24m * Still visible" in frame
    with editor(path, "* Intro\n" + "lorem 字 🙂\n" * 55000 + "** Last\n") as (send, check):
        assert b"\x1b[1m\x1b[38;5;24m * Last" in send(b"\x1b>", b"55003:1")
        assert b"\x1b[1m\x1b[38;5;61m* Intro" in send(b"\x1b<", b"1:1")
    # Both delimiters are outside the paint window. Language coloring in
    # the middle of the block must survive a local edit and undo.
    source = ("#+BEGIN_SRC Python\r\n" + "print('value')\r\n" * 1450
              + "print('Target')\r\n" + "print('x')\r\n" * 950 + "#+END_SRC\r\n** Real")
    with editor(path, source) as (send, check):
        assert b"\x1b[38;5;94m'Target'" in send(b"\x1bgg1452\r", b"1452:1")
        assert b"xprint(\x1b[38;5;94m'Target'" in send(b"x", b"1452:2")
        check(undo, source)
    source = "#+BeGiN_Example\r\n" + "a🙂b\r\n" * 13500 + "** Pseudo\r\n#+END_example\r\n** Real\r\n"
    with editor(path, source) as (send, check):
        end = send(b"\x1b>", b"13505:1")
        assert b"\x1b[2K\x1b[38;5;24m** Pseudo" in end and b"\x1b[1m\x1b[38;5;24m * Real" in end
        send(b"\x1b<!", b"1:2")
        assert b"\x1b[1m\x1b[38;5;24m * Pseudo" in send(b"\x1b>", b"13505:1")
        send(undo, b"1:1")
        assert b"\x1b[2K\x1b[38;5;24m** Pseudo" in send(b"\x1b>", b"13505:1")
    print("Org faces, inline styles, blocks, live customization, theme and large file passed")
    with editor(root / "scratch.txt", "红😀xyz") as (send, check):
        paint = evaluate("""(begin (define-face! 'review 'warning 'underline 'background)
                          (overlay-put! 'note 2 4 'review))""", b"=> note")
        assert b"\x1b[4m" in paint and b"\x1b[48;5;" in paint
        send(b"!", b"1:2")
        evaluate("(begin (overlay-clear!) (error 'test (string-append \"Hold\" \" on\")))", b"Hold on")
        send(b"\x06\x06", b"1:4")
        evaluate("(overlays-at-point)", b"=> ((note 3 5 review))")
        evaluate("(overlay-put! 'front 3 4 'error)", b"=> front")
        evaluate("(overlays-at-point)", b"=> ((front 3 4 error) (note 3 5 review))")
        check(b"\x04", "!红😀yz")
        evaluate("(overlays-at-point)", b"=> ()")
        check(undo + undo, "红😀xyz")
        send(b"\x1bxrenderer-status\r", b"Metal requires Cocoa")
    print("Layering, rebasing, failed evaluation and overlay invalidation passed")
    # Equal characters on both sides make the minimal text diff ambiguous.
    # Forward, undo and redo must track the actual edit even after motion.
    with editor(root / "repeat.txt", "aaaa") as (send, check):
        evaluate("(overlay-put! 'flag 0 1 'warning)", b"=> flag")
        send(b"a\x01", b"1:2")
        evaluate("(overlays-at-point)", b"=> ()")
        send(b"\x06", b"1:2")
        evaluate("(overlays-at-point)", b"=> ((flag 1 2 warning))")
        send(undo, b"1:1")
        evaluate("(overlays-at-point)", b"=> ((flag 0 1 warning))")
        send(redo, b"1:2")
        evaluate("(overlays-at-point)", b"=> ((flag 1 2 warning))")
        check(undo, "aaaa")

    # The debugger gets a literal argv and its own resumable PTY. Loading
    # an executable must not run it or expand a project name in the shell.
    binary = root / "debug $HOME 'demo'; touch oops"
    binary.write_text("#!/bin/sh\nexit 6\n")
    binary.chmod(0o700)
    lldb = root / "lldb"
    lldb.write_text("""#!/bin/sh
set -eu
test "$1" = --no-lldbinit
test "$2" = --file
test "$3" = "$EXPECTED"
echo $$ >> debugger-launches
echo Debugger-ready
read line
test "$line" = quit
""")
    lldb.chmod(0o700)
    with editor(root / "main.cpp", "int main() {}\n", PATH=f"{root}:/usr/bin:/bin",
                EXPECTED=str(binary.resolve())) as (send, check):
        for i in range(2):
            send(b"\x03lb", b"Debug executable")
            send(str(binary).encode() + b"\r", b"Debugger-ready")
            send(b"quit\r" if i else b"\x1d", b"Shell exited" if i else b"Terminal hidden")
        assert len((root / "debugger-launches").read_text().splitlines()) == 1
        assert not (root / "oops").exists()
    print("Debugger selection, literal argv and terminal resume passed")
