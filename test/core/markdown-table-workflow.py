# SPDX-License-Identifier: GPL-3.0-or-later
"""GFM table edits share Markdown keys and preserve column identity."""
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, redo, undo

align, table, insert = b"\x03\x03", b"\x03\x14", b"\x03|"
backtab, end, all_text = b"\x1b[Z", b"\x1b>", b"\x18h"
up, down, right, left = (b"\x1b[" + bytes([key]) for key in b"ABCD")


def mx(action):
    return b"\x1bxmarkdown-table-" + action.encode() + b"\r"


with TemporaryDirectory() as tmp:
    path = Path(tmp) / "notes.md"
    source = "H|V\n:-|-:\n猫|12\n犬|3"
    pretty = "| H    |    V |\n| :--- | ---: |\n| 猫   |   12 |\n| 犬   |    3 |"
    with editor(path, source) as (send, check):
        check(align, pretty)
        check(undo, source)
        check(redo + b"\t!", pretty.replace("V", "!V"))
        check(undo, pretty)
        check(b"\t\t" + backtab + b"?", pretty.replace("猫", "?猫"))
    with editor(path, source) as (send, check):
        check(b"\t\r\r!", pretty.replace("3 |", "!3 |"))
        check(undo + b"\tX", pretty + "\n| X     |      |")
        check(undo + table + b"k", pretty)
        send(b"\x1b<" + table + b"k", b"Cannot remove the header")
        check(b"", pretty)

    quote = "> | x | t |\r\n> |:--:|:-|\r\n> |a\\|b| \x60x|y\x60 |\r\n"
    aligned = "> |   x   | t     |\r\n> | :---: | :---- |\r\n> | a\\|b  | \x60x|y\x60 |\r\n"
    with editor(path, quote) as (send, check):
        check(align, aligned)
        check(b"\x0e\x0e\x05\x1b\rZ", aligned + "> |       | Z      |\r\n")
        check(undo + undo, aligned)
    with editor(path, "ab|cd\n-|-\nx|y") as (send, check):
        moved = "| cd  | ab  |\n| --- | --- |\n| y   | x   |"
        check(table + right, moved)
        check(table + b"cX" + table + b"a",
              "| cd  | X    | ab  |\n| --- | :--- | --- |\n| y   |      | x   |")
        check(table + b"d", moved)
        check(table + left, "| ab  | cd  |\n| --- | --- |\n| x   | y   |")
    with editor(path, source) as (send, check):
        swapped = "\n".join(pretty.splitlines()[:2] + pretty.splitlines()[2:][::-1])
        check(b"\r" + table + down, swapped)
        check(table + up, pretty)
        check(table + right,
              "|    V | H    |\n| ---: | :--- |\n|   12 | 猫   |\n|    3 | 犬   |")
    with editor(path, "p\r\n\r\nnext") as (send, check):
        check(b"\x0e" + insert + b"2x1\r",
              "p\r\n|     |     |\r\n| --- | --- |\r\n|     |     |\r\nnext")
        check(undo, "p\r\n\r\nnext")
    tsv = "A\tB\r\nab|c\tk\r\n"
    with editor(path, tsv) as (send, check):
        check(all_text + insert, "| A     | B   |\r\n| ----- | --- |\r\n| ab\\|c | k   |\r\n")
        check(undo, tsv)

    for marker in ("~~~md\n", "> \x60\x60\x60md\n"):
        prefix = "> " if marker.startswith(">") else ""
        code = marker + "".join(prefix + s + "\n" for s in ("a|b", "-|-", "x|y"))
        with editor(path, code) as (send, check):
            send(b"\x0e" + mx("align"), b"Place point in a Markdown table")
            check(b"", code)
    for text, reason in [("a | b\n--- | --- | ---", b"Place point"),
                         ("a|b\n-|-\nx|y|z", b"wider than the Markdown header")]:
        with editor(path, text) as (send, check):
            send(mx("align"), reason)
            check(b"", text)
    with editor(path, "ordinary | words") as (send, check):
        check(end + b"\rtext", "ordinary | words\ntext")

print("Markdown table alignment, navigation, structural edits, conversion and fence guards passed")
