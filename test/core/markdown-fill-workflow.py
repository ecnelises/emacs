# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise paragraph, region and automatic Markdown filling in a PTY."""
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, undo, redo


def mx(name):
    return b"\x1bx" + name.encode() + b"\r"


def column(width):
    return b"\x18f" + str(width).encode() + b"\r"


fill, all_text, end = b"\x1bq", b"\x18h", b"\x1b>"
with TemporaryDirectory() as tmp:
    path = Path(tmp) / "段落.md"
    intro = "# heading for our file\r\n\r\n"
    source = intro + ("> 009. [x] one two three four five six seven\r\n"
                      "> 010. [ ] next one two three four five\r\n")
    first = intro + ("> 009. [x] one two\r\n>          three\r\n"
                     ">          four five\r\n>          six seven\r\n")
    both = first + "> 010. [ ] next one\r\n>          two three\r\n>          four five\r\n"
    with editor(path, source) as (send, check):
        check(column(20) + b"\x0e\x0e" + fill, first + source[source.index("> 010."):])
        check(undo, source)
        check(all_text + mx("fill-region"), both)
        check(undo, source)
        check(redo, both)
        check(b"\x07\x1b<\x0e\x0e\x0e" + mx("markdown-fill-paragraph"), both)

    source = 'one [a b](<x y> "z") two `ab cd` three  \nnext hard line\\\nlast line'
    result = 'one\n[a b](<x y> "z")\ntwo `ab cd`\nthree  \nnext hard\nline\\\nlast line'
    with editor(path, source) as (send, check):
        check(column(12) + b"\x06" * 2 + fill, result)
        check(fill, result)
        check(undo, source)
        check(mx("fill-paragraph"), result)

    literal = ("Title in the heading\n====================\n"
               "# a very long heading\n\n"
               "[a ref]: <notes file.txt>\n"
               "    def this_is_code(x):\n"
               "    return x + 1\n\n"
               "a | b\n--- | ---\nx XX | zzz\n\n"
               "~~~ocaml\nlet x = 1 + 2\n~~~\n"
               "> ~~~scheme\n> (display 'foo)\n> ~~~\n")
    with editor(path, literal + "a b c d e f g") as (send, check):
        check(column(8) + all_text + fill, literal + "a b c d\ne f g")
        check(undo, literal + "a b c d e f g")

    raw = ("+++\ntitle = \"many words with spaces\"\n+++\n"
           "<!--\n\nleave these words alone\n-->\n"
           "$$\n\\sum x = y + 10\n$$\n"
           "<pre>\n\none two three four five\n</pre>\n")
    with editor(path, raw + "one two three") as (send, check):
        check(column(8) + all_text + fill, raw + "one two\nthree")
        check(undo, raw + "one two three")
        check(b"\x07\x1b<" + b"\x0e" * 5 + fill, raw + "one two three")

    with editor(path, "这是一段中文，下一句话。还有第三行！\n") as (send, check):
        check(column(10) + fill, "这是一段中\n文，下一句\n话。还有第\n三行！\n")

    # Keep point on the same word even as joins and breaks move it.
    with editor(path, "- alpha beta\n  gamma delta\n- keep this other line") as (send, check):
        check(column(11) + b"\x0e\x06\x06" + fill + b"!",
              "- alpha\n  beta\n  !gamma\n  delta\n- keep this other line")

    for source, keys, result in [
        ("- [ ] ", b"one two three four ", "- [ ] one\n      two\n      three\n      four "),
        ("> > ", b"one two three ", "> > one two\n> > three "),
        ("~~~scheme\n(display", b" hello world ", "~~~scheme\n(display hello world "),
        ("title | field\n--- | ---\nname |", b" demo value ", "title | field\n--- | ---\nname | demo value "),
        ("# heading", b" many words ", "# heading many words "),
        ("a [label", b" many words ", "a [label many words "),
        ("a [label](<dest", b" many words ", "a [label](<dest many words "),
        ("a `one", b" many words ", "a `one many words "),
        ("a `one   two`", b" next ", "a\n`one   two`\nnext "),
    ]:
        with editor(path, source) as (send, check):
            check(column(12) + mx("auto-fill-mode") + end + keys, result)

    many = "- neighboring item\n" * 4000
    with editor(path, many + "> 009. [x] ") as (send, check):
        check(column(20) + mx("auto-fill-mode") + end + b"one two three four five ",
              many + "> 009. [x] one two\n>          three\n>          four five ")
    hidden = "~~~racket\n\n" + "(define n 42)\n\n" * 8000
    with editor(path, hidden + "last code") as (send, check):
        check(column(12) + end + fill + mx("auto-fill-mode") + b" sample text ",
              hidden + "last code sample text ")
