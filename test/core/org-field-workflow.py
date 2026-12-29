# SPDX-License-Identifier: GPL-3.0-or-later
"""Table field drafts, wrapping, guides and simultaneous source navigation."""
from pathlib import Path
from tempfile import TemporaryDirectory
import os

from editor_pty import editor, undo
from org_upstream import mx, upstream

wrap = b"\x1b[13;3u"
field = b"\x03" + bytes([96])
prefix = b"\x15"
enter = b"\x03\x03"
right = b"\x06"
down = b"\x0e"
examples = [
    ("| Text | I |\n|------+---|\n| one two | a |\n| three | b |\n", 2, 6, 0, None,
     "| Text      | I |\n|-----------+---|\n| one       | a |\n| two three | b |\n"),
    ("| one | x |\n| two | y |\n", 1, 2, 0, 4,
     "| one two | x |\n|         | y |\n"),
    ("| a b c d | 1 |\n| e | 2 |\n", 0, 2, 1, None, "| a b c | 1 |\n| d e   | 2 |\n"),
    ("| long word here | a |\n| two three | b |\n| ends | c |\n", 0, 2, 2, 2,
     "| long word here | a |\n| two three ends | b |\n|                | c |\n"),
    ("| long word here | a |\n| two three | b |\n| ends | c |\n", 0, 2, 2, -1,
     "| long word here | a |\n| two three ends | b |\n|                | c |\n"),
    ("| one two three four | 1 |\n| eight | 2 |\n", 0, 2, 1, 4,
     "| one two | 1 |\n| three   | 2 |\n| four    |   |\n| eight   |   |\n"),
    ("| one two | c |\n| three | d |\n", 0, 2, 1, 1,
     "| one two three | c |\n|               | d |\n"),
]
with TemporaryDirectory(prefix="rev-field-") as tmp:
    root = Path(tmp)
    path = root / "grid.org"
    for text, row, col, span, arg, expected in examples:
        if "ORG_SOURCE" in os.environ:
            mark = (f"(push-mark (save-excursion (forward-line {span}) (forward-char {col}) (point)) t t)"
                    if span else "")
            ref = upstream(root, text, f"""(require 'org-table) (forward-line {row}) (forward-char {col})
              (setq transient-mark-mode t) {mark}
              (org-table-wrap-region {arg or 'nil'}) (princ (buffer-string))""")
            assert ref == expected, (text, ref)
        move = down * row + right * col + (b"\0" + down * span if span else b"")
        argkeys = b"" if arg is None else prefix if arg == 4 else b"".join(b"\x1b" + bytes([n]) for n in str(arg).encode())
        with editor(path, text) as (send, check):
            check(move + argkeys + wrap, expected)
            check(undo, text)
    print(f"{len(examples)} field splits, joins, region wraps and insertions passed", flush=True)
    # The field editor and the canonical Org text refer to the same
    # component. A named reference survives moving it down the document,
    # editing the field, recalculation, undo, and reopening from disk.
    doc = "#+NAME: price\n| 2 |\n\n| 6 |\n#+TBLFM: $1=remote(price,@1$1)*3\n"
    moved = "notes\n" + doc
    edited = moved.replace("| 2 |", "| 7 |")
    updated = edited.replace("| 6 |", "| 21 |")
    with editor(path, doc) as (send, check):
        send(b"notes\r" + down + right * 2 + field, b"Edit field @1$1")
        check(b"\x01\x0b7" + enter, edited)
        send(mx("org-table-iterate-buffer-tables"), b"Buffer tables recalculated")
        check(b"", updated)
        check(undo, edited)
        check(undo, moved)
    with editor(path, path.read_text()) as (send, check):
        send(b"\x1b>\x10" + enter, b"Table recalculated")
        check(b"", moved)
    text = "| hello | 中国 |\r\n| long  | 二   |\r\n#+TBLFM: $1=$2\r\n"
    with editor(path, text) as (send, check):
        send(right * 10 + field, b"Edit field @1$2")
        check(b"\x05\r  " + "计划".encode() + enter,
              "| hello | 中国 计划 |\r\n| long  | 二        |\r\n#+TBLFM: $1=$2\r\n")
        check(undo, text)
        send(b"\x01" + right * 2 + field, b"Edit field @1$1")
        send(b"|broken" + enter, b"Invalid character in a table cell")
        send(b"\x03\x0b", b"Field edit cancelled")
        check(b"", text)
        send(b"\x01" + right * 2 + b"\x00" + down + right * 9 + wrap, b"Select one table column")
        check(b"\x07", text)
    with editor(path, text) as (send, check):
        send(right * 2 + field, b"Edit field @1$1")
        send(b"\x18oX\x18o" + enter, b"Source closed, changed or narrowed")
        send(b"\x03\x0b", b"Field edit cancelled")
        check(undo, text)
    print("Guarded multiline drafts, invalid fields, concurrent source edit, CJK, CRLF and undo passed", flush=True)
    text = "| <6> | Data |\n| Heading | Value |\n|---------+-------|\n" + "".join(
        f"| item-{i} | row-{i} |\n" for i in range(60)) + "\nEnd\n"
    with editor(path, text, size=(9, 100)) as (send, check):
        send(mx("org-table-header-line-mode"), b"org-table-header-line-mode on")
        data = send(mx("goto-line") + b"45\r", b"item-41")
        assert b"Heading" in data, data[-450:]
        send(right * 2 + prefix * 2 + field, b"Following table fields")
        send(down, b"@45$1  item-42")
        send(down, b"@46$1  item-43")
        send(b"\x1b>" + mx("org-table-follow-field-mode"), b"org-table-follow-field-mode on")
        check(b"", text)
    print("Per-window pinned header and field tracking passed")

    text = "| 2 |   |\n| 5 |   |\n#+TBLFM: $2=$1*3\n"
    with editor(path, text) as (send, check):
        send(b"\x03{", b"Formula debugging on")
        send(prefix + b"\x03*", b"@1$2  $1*3  =>")
        send(b" ", b"@2$2  $1*3  =>")
        send(b"q", b"Formula debugging cancelled")
        check(b"", text)
        send(prefix + b"\x03*", b'@1$1="2"')
        check(b"!", "| 2 |  6 |\n| 5 | 15 |\n#+TBLFM: $2=$1*3\n")
        check(undo, text)
        send(b"\x03{", b"Formula debugging off")
    print("Formula stepper, inputs, abort without partial updates, finish and undo passed", flush=True)
    text = "| A | B |\n|---+---|\n| 2 |   |\n| 5 |   |\n#+TBLFM: $2='(+ $1 (* 2 3));N\n"
    with editor(path, text) as (send, check):
        send(b"\x03'", b"Edit formulas.")
        send(b"\x1b[1;4B", b"Field @2$1 = 2")
        send(b"\x1b[1;4B", b"Field @3$1 = 5")
        send(b"\x1b[1;4A", b"Field @2$1 = 2")
        send(b"\x1b[1;3B", b"Other window line 2")
        send(b"\x1b[1;3A", b"Other window line 1")
        send(b"\t", b"Indented formula")
        send(b"\t", b"Folded formula")
        send(b"\t", b"Indented formula")
        send(b"\x03\x08recalc\r", b"Formulas applied")
        check(b"", text.replace("| 2 |   |", "| 2 |  8 |").replace("| 5 |   |", "| 5 | 11 |")
              .replace("| A | B |", "| A |  B |").replace("|---+---|", "|---+----|"))
        check(undo, text)
    print("Formula editor source navigation, scroll, menu, indentation and evaluation passed", flush=True)

    standard = "* Report\n| Key | Val |\n|-----+-----|\n| a   | b   |\nTail\n"
    border = "* Report\n+-----+-----+\n| Key | Val |\n+-----+-----+\n| a   | b   |\n+-----+-----+\nTail\n"
    stripped = standard.replace("|-----+-----|\n", "")
    for source, expected in [(standard, border), (border, stripped)]:
        if "ORG_SOURCE" in os.environ:
            ref = upstream(root, source, "(require 'org-table) (forward-line 1) (org-table-convert) (princ (buffer-string))")
            assert ref == expected, ref
        with editor(path, source) as (send, check):
            check(down + mx("org-table-convert"), expected)
            check(undo, source)
    with editor(path, border) as (send, check):
        send(down * 4 + right * 3 + b"\x03'", b"Edit source.")
        longer = border.replace("+-----+-----+", "+-------+-----+").replace("Key |", "Key   |").replace("a   |", "abcde |")
        check(b"bcde" + b"\x03'", longer)
        check(undo, border)
        send(b"\x1b<\x0e" + mx("org-edit-table.el"), b"Edit source.")
        send(b"X\x03'", b"outer borders")
        send(b"\x03\x0b", b"source edit cancelled")
        check(b"", border)
    with editor(path, "Top\r\n\r\n") as (send, check):
        check(down + b"\x03~2x2\r", "Top\r\n+---+---+\r\n|   |   |\r\n+---+---+\r\n|   |   |\r\n+---+---+\r\n")
        check(undo, "Top\r\n\r\n")
    with editor(path, "+---+---+\n| span  |\n+---+---+\n") as (send, check):
        send(mx("org-table-convert"), b"rectangular boxed table cells")
    print("Boxed table creation, conversion, edit, undo and malformed span rejection passed", flush=True)
    lines = "".join(f"Line {i:03}\n" for i in range(100))
    with editor(path, lines) as (send, check):
        send(b"\x182\x1b\x16", b"Other window line ")
        send(b"\x1b3" + mx("scroll-other-window-down"), b"Other window line ")
        check(b"X", "X" + lines)
        check(undo, lines)
    print("Independent scroll in a second window showing the same document passed")
