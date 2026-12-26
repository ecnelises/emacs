# SPDX-License-Identifier: GPL-3.0-or-later
"""Spreadsheet behavior from GNU ELPA Org 9.8.13, with optional live comparison."""
from pathlib import Path
import os
from tempfile import TemporaryDirectory

from editor_pty import editor, undo
from org_upstream import mx, upstream

examples = [
    ("| 1 | 2 |\n| 3 | 4 |\n| | |\n",
     "@>=vsum(@1..@-1)",
     "| 1 | 2 |\n| 3 | 4 |\n| 4 | 6 |\n"),
    ("| a | b | |\n|---+---+---|\n| 1 | 2 | |\n| 3 | 4 | |\n|---+---+---|\n|  | | |\n",
     "@>$1..@>$3=vsum(@I..@II);N::$3=$1+$2",
     "| a | b |    |\n|---+---+----|\n| 1 | 2 |  3 |\n| 3 | 4 |  7 |\n|---+---+----|\n| 4 | 6 | 10 |\n"),
    ("| 1 | 2 | |\n| 2 | 4 | |\n",
     "$3=if(@#==1,$1,0)",
     "| 1 | 2 | 1 |\n| 2 | 4 | 0 |\n"),
    ("| 1 | 1 | |\n| 2 | 2 | |\n",
     "$3=$1+$2::@1$3=10",
     "| 1 | 1 | 10 |\n| 2 | 2 |  4 |\n"),
    ("|1|2|3|\n| 4 | 5 | 6 |\n| 7 | 8 | 9 |\n",
     "@2$2..@3$3=@#*$#",
     "| 1 | 2 | 3 |\n| 4 | 4 | 6 |\n| 7 | 6 | 9 |\n"),
    ("#+NAME: costs\n| 1 | 2 |\n| 3 | 4 |\n\n| A | |\n| B | |\n",
     "$2=remote(costs,@@#$2)",
     "#+NAME: costs\n| 1 | 2 |\n| 3 | 4 |\n\n| A | 2 |\n| B | 4 |\n"),
    ("#+name: price-list\n|A|B|\n|---+---|\n|1|6|\n|3|9|\n\n| 2 | | |\n",
     "$2=vsum(remote(price-list,@2$2..@>$2))::$3=$2*$1",
     "#+name: price-list\n|A|B|\n|---+---|\n|1|6|\n|3|9|\n\n| 2 | 15 | 30 |\n"),
    ("| ! | x | y | z |\n| $ | k=2 | | |\n| # | 2 | 5 | |\n| * | 3 | 4 | |\n|   | 7 | 8 | |\n",
     "$4=$x*$y*$k",
     "| ! |   x | y |  z |\n| $ | k=2 |   |    |\n| # |   2 | 5 | 20 |\n| * |   3 | 4 | 24 |\n|   |   7 | 8 |    |\n"),
    ("* Sales\n:PROPERTIES:\n:FACTOR: 3\n:END:\n** Week\n| 1 | |\n| 2 | |\n",
     "$2=$1*$PROP_FACTOR",
     "* Sales\n:PROPERTIES:\n:FACTOR: 3\n:END:\n** Week\n| 1 | 3 |\n| 2 | 6 |\n"),
    ("| 1:15 | 02:10:25 | | | |\n",
     "$3=$1+$2;T::$4=$2-$1;U::$5=$1*2;t",
     "| 1:15 | 02:10:25 | 03:25:25 | 00:55 | 2.50 |\n"),
    ("| A | Bob | A | |\n| B | Eve | B | |\n",
     "$4='(org-lookup-first $3 '(@1$1..@2$1) '(@1$2..@2$2))",
     "| A | Bob | A | Bob |\n| B | Eve | B | Eve |\n"),
    ("| abc | 12 | |\n",
     "$3='(concat $1 \":\" $2)",
     "| abc | 12 | abc:12 |\n"),
    ("| 30 | | | | |\n",
     "$2=sin($1);D::$3=round(-2.5)::$4=ln(100);%.3f::$5=sin(1);R",
     "| 30 | 0.5 | -3 | 4.605 | 0.84147098 |\n"),
    ("| 1 | 2 | 3 | | | | | |\n",
     "$4=vmedian($1..$3)::$5=vvar($1..$3)::$6=vlen($1..$3)::$7=vsdev($1..$3)::$8=log(8,2)",
     "| 1 | 2 | 3 | 2 | 1 | 3 | 1 | 3 |\n"),
    ("| 3 | | | | | | |\n",
     "$2=1/$1;F::$3=1/$1;f4::$4=1/$1;s3::$5=1/$1;%.2e::$6=1/$1;p4::$7=1/$1;n5",
     "| 3 | 1:3 | 0.3333 | 3.33e-1 | 3.33e-01 | 0.3333 | 0.33333 |\n"),
    ("| word | | 3 | | | |\n",
     "$4=vsum($1..$3);N::$5=vmean($1..$3);EN::$6=vmean($1..$3);E",
     "| word |   | 3 | 3 | 1 | nan |\n"),
    ("| 15 | 4 | | |\n",
     "$3=if($2>2,string(\"ok\"),string(\"bad\"))::$4=$1%$2",
     "| 15 | 4 | ok | 3 |\n"),
    ("| Head | $ |\n|---+---|\n| 3 | 2 |\n| 4 | 3 |\n|---+---|\n|sum| |\n",
     "@>$2=vsum(@-II$2..@-I$2)",
     "| Head | $ |\n|------+---|\n|    3 | 2 |\n|    4 | 3 |\n|------+---|\n|  sum | 5 |\n"),
    ("| 1 | 2 | 3 | |\n| 5 | 6 | 7 | |\n",
     "$>=vsum($<..$>>)",
     "| 1 | 2 | 3 |  6 |\n| 5 | 6 | 7 | 18 |\n"),
    ("| 1 | 2 | | |\n| 4 | 5 | | |\n",
     "$3=$-2+$-1::$4=$3+@1$1",
     "| 1 | 2 | 3 |  4 |\n| 4 | 5 | 9 | 10 |\n"),
    ("| 1 | 3 |  |\n| 2 | 5 |  |\n",
     "$3=if($1==1,0,($2-3)/($1-1))",
     "| 1 | 3 | 0 |\n| 2 | 5 | 2 |\n"),
    ("| 1 | 3 | |\n| 2 | 5 | |\n",
     "$3=$1*$2;%.2f",
     "| 1 | 3 |  3.00 |\n| 2 | 5 | 10.00 |\n"),
    ("| 1 | 2 | |\n| 3 | 4 | |\n",
     "$3=($1+$2)/2;%.2f",
     "| 1 | 2 | 1.50 |\n| 3 | 4 | 3.50 |\n"),
    ("| 4 | | | |\n",
     "$2=exp(1)::$3=ceil(1.23)::$4=abs(-$1)",
     "| 4 | 2.7182818 | 2 | 4 |\n"),
]

with TemporaryDirectory() as t:
    path = Path(t) / "sheet.org"
    for i, (before, formula, after) in enumerate(examples):
        suffix = "#+TBLFM: " + formula + "\n"
        original, expected = before + suffix, after + suffix
        if "ORG_SOURCE" in os.environ:
            actual = upstream(t, original, r"""(search-forward "#+TBLFM:")
                (forward-line -1) (search-forward "|") (org-table-recalculate t)
                (princ (buffer-string))""")
            assert actual == expected, (i, actual, expected)
        with editor(path, original) as (send, check):
            send(b"\x1b>\x10\x03\x03", b"Table recalculated")
            check(b"", expected)
            check(undo, original)
    print("Org table formula comparisons passed", len(examples), flush=True)

    # GNU's remote() resolves local labels first, then heading IDs.
    # Only the explicit Rev command can consult another open buffer.
    prices = path.with_name("prices.org")
    other = path.with_name("second.org")
    source = ("* 价格\n:PROPERTIES:\n:ID: prices-01\n:END:\n\n"
              "| Name | Qty |\n|---+---|\n| 中文 | 6 |\n| 电 | 9 |\n")
    prices.write_text(source)
    cell = "| 2 | | |\n"
    suffix = "#+TBLFM: $2=vsum(remote(prices-01,@2$2..@>$2))::$3=$2*$1\n"
    original, expected = cell + suffix, "| 2 | 15 | 30 |\n" + suffix
    local = "#+NAME: PRICES-01\n\n|X|99|\n\n"
    direct = "#+TBLFM: $2=remote(prices-01,@1$2)::$3=$2*$1\n"
    for before, after in ((original, expected), (local + cell + direct, local + "| 2 | 99 | 198 |\n" + direct)):
        if "ORG_SOURCE" in os.environ:
            actual = upstream(t, before, r"""(require 'org-id)
                (let ((org-id-locations (make-hash-table :test 'equal))
                      (org-id-locations-file (expand-file-name "ids"))
                      (org-id-track-globally t))
                  (org-id-add-location "prices-01" (expand-file-name "prices.org"))
                  (search-forward "#+TBLFM:") (forward-line -1) (search-forward "|")
                  (org-table-recalculate t) (princ (buffer-string)))""")
            assert actual == after, (actual, after)
        with editor(path, before, companions=[prices]) as (send, check):
            send(b"\x1b>\x10\x03\x03", b"Table recalculated")
            check(b"", after)
            check(undo, before)
        assert prices.read_text() == source

    def visit(p):
        return b"\x18\x06" + str(p).encode() + b"\r"

    with editor(path, original, companions=[prices]) as (send, check):
        send(visit(prices) + b"\x1b>\x10\x01\x13" + b"9\r\x02\x00\x06" + b"4", b"| 4 |")
        send(visit(path) + mx("org-table-iterate-buffer-tables"), b"Buffer tables recalculated")
        check(b"", "| 2 | 10 | 20 |\n" + suffix)
        assert prices.read_text() == source
        check(undo, original)
        check(visit(prices) + undo, source, prices)
    combined = source + "\n" + original
    with editor(path, combined) as (send, check):
        send(b"\x1b>\x10\x03\x03", b"Table recalculated")
        check(b"", source + "\n" + expected)
        check(undo, combined)
    with editor(path, combined, companions=[prices]) as (send, check):
        send(b"\x1b>\x10\x03\x03", b"Duplicate table entry ID")
        check(b"", combined)
    for documents, error in [
        ([], b"Unknown named table"),
        ([prices, other], b"Duplicate table entry ID"),
        ([other], b"No table in ID entry"),
    ]:
        other.write_text("* Empty\n:PROPERTIES:\n:ID: prices-01\n:END:\n"
                         "#+begin_example\n| 1 | 123 |\n#+end_example\n** Child\n| 1 | 456 |\n")
        with editor(path, original, companions=documents) as (send, check):
            send(mx("org-table-recalculate"), error)
            check(b"", original)
    other.write_text("#+NAME: prices-01\n| 1 | 3 |\n")
    with editor(path, original, companions=[other]) as (send, check):
        send(mx("org-table-iterate"), b"Unknown named table")
        check(b"", original)
    with editor(path, original, companions=[prices]) as (send, check):
        send(visit(prices) + b"\x1b<\x00\x05\x18nn", b"C-x n w to widen")
        send(b"\x07" + visit(path) + mx("org-table-iterate"), b"Unknown named table")
        check(b"", original)
    two = original + "\n| 1 | |\n#+TBLFM: $2=remote(missing,@1$2)\n"
    with editor(path, two, companions=[prices]) as (send, check):
        send(mx("org-table-recalculate-buffer-tables"), b"Unknown named table")
        check(b"", two)
    auto = "| # | |\n#+TBLFM: $2=remote(prices-01,@2$2)\n"
    with editor(path, auto, companions=[prices]) as (send, check):
        send(b"\t", b"Unknown named table")
        send(b"\x06\x06\r", b"Unknown named table")
        check(b"", auto)
    print("Open Org entry IDs, label priority, unsaved prices and source isolation passed", flush=True)

    for formula, error in [
        ("$2=remote(missing,@1$2)", b"Unknown named table"),
        ("$2=12::$3=$1/0", b"Division by zero"),
        ("$2='(load \"other\")", b"numeric table value"),
        ("$2='(concat $1 \"|\")", b"one cell"),
        ("$2=2;f99999", b"Unsupported table format"),
        ("$2=2^1000000000", b"exponent out of bounds"),
        ("$2=$3::$3=1/0", b"Division by zero"),
    ]:
        original = "| 1 | 2 | 3 |\n#+TBLFM: " + formula + "\n"
        with editor(path, original) as (send, check):
            send(b"\x15\x03*", error)
            check(b"", original)

    doc = "| 2 | | |\n#+TBLFM: $2=$3+1::$3=$1\n"
    with editor(path, doc) as (send, check):
        send(mx("org-table-iterate"), b"Table recalculated")
        check(b"", doc.replace("2 | |", "2 | 3 | 2"))
        check(undo, doc)
    doc = "| 1 |\n#+TBLFM: $1=$1+1\n"
    with editor(path, doc) as (send, check):
        send(mx("org-table-iterate"), b"did not converge")
        check(b"", doc)
    print("Rejected unsafe, circular and invalid formulas atomically", flush=True)

    doc = ("| A | B | C |\n|---+---+---|\n| 1 | 2 | 3 |\n| 4 | 5 | 9 |\n"
           "#+TBLFM: $3=$1+$2::@3$2=@2$2+3\n")
    position = b"\x0e\x0e" + b"\x06" * 6
    ops = [
        ("org-table-insert-column", b"\x1b[1;4C",
         "| A |   | B | C |\n|---+---+---+---|\n| 1 |   | 2 | 3 |\n| 4 |   | 5 | 9 |\n"
         "#+TBLFM: $4=$1+$3::@3$3=@2$3+3\n"),
        ("org-table-move-column-right", b"\x1b[1;3C",
         "| A | C | B |\n|---+---+---|\n| 1 | 3 | 2 |\n| 4 | 9 | 5 |\n"
         "#+TBLFM: $2=$1+$3::@3$3=@2$3+3\n"),
        ("org-table-move-row-down", b"\x1b[1;3B",
         "| A | B | C |\n|---+---+---|\n| 4 | 5 | 9 |\n| 1 | 2 | 3 |\n"
         "#+TBLFM: $3=$1+$2::@2$2=@3$2+3\n"),
        ("org-table-insert-row", b"\x1b[1;4B",
         doc.replace("| 1 |", "|   |   |   |\n| 1 |").replace("@3$2=@2", "@4$2=@3")),
        ("org-table-kill-row", b"\x1b[1;4A",
         doc.replace("| 1 | 2 | 3 |\n", "").replace("@3$2=@2", "@2$2=@INVALID")),
        ("org-table-transpose-table-at-point", None,
         "| A | 1 | 4 |\n| B | 2 | 5 |\n| C | 3 | 9 |\n#+TBLFM: $3=$1+$2::@3$2=@2$2+3\n"),
        ("org-table-blank-field", None, doc.replace("| 1 | 2 |", "| 1 |   |")),
        ("org-table-copy-down 1", mx("org-table-copy-down"), doc.replace("| 4 | 5 |", "| 4 | 3 |")),
        ("org-table-move-cell-left", None, doc.replace("| 1 | 2 |", "| 2 | 1 |")),
    ]
    for command, keys, expected in ops:
        if "ORG_SOURCE" in os.environ:
            actual = upstream(t, doc, f"(forward-line 2) (org-table-goto-column 2) ({command}) (princ (buffer-string))")
            assert actual == expected, (command, actual, expected)
        with editor(path, doc) as (send, check):
            check(position + (keys or mx(command)), expected)
            check(undo, doc)
    with editor(path, doc) as (send, check):
        check(position + b"\x1b[1;4D", "| A | C |\n|---+---|\n| 1 | 3 |\n| 4 | 9 |\n#+TBLFM: $2=$1+$INVALID\n")
        check(undo, doc)
    print("Column, row, field edits and absolute reference updates passed", flush=True)

    doc = "| 2 |   |\r\n| 4 |   |\r\n"
    with editor(path, doc) as (send, check):
        send(b"\x06" * 6 + b"\x03=", b"Formula for $2")
        send(b"$1*2\r", b"Table formula updated")
        expected = "| 2 | 4 |\r\n| 4 | 8 |\r\n#+TBLFM: $2=$1*2\r\n"
        check(b"", expected)
        send(b"\x03?", b"Field @1$2 = 4")
        send(b"\x03'", b"Edit formulas.")
        send(b"\x05\x7f3\x03\x11", b"Formula edit cancelled")
        check(b"", expected)
        send(b"\x03'", b"Edit formulas.")
        send(b"\x05\x7f3\x15\x03\x03", b"Formulas applied")
        check(b"", "| 2 |  6 |\r\n| 4 | 12 |\r\n#+TBLFM: $2=$1*3\r\n")
        check(undo, expected)
        check(undo, doc)
    with editor(path, "| 2 | ==$1+1 |\n| 4 |   |\n") as (send, check):
        check(b"\x06" * 7 + b"\x03\x03", "| 2 | 3 |\n| 4 |   |\n#+TBLFM: @1$2=$1+1\n")
    doc = "#+name: a\n| 2 | |\n#+TBLFM: $2=$1*2\n\n| 3 | |\n#+TBLFM: $2=remote(a,@1$2)+$1\n"
    with editor(path, doc) as (send, check):
        check(mx("org-table-iterate-buffer-tables"), doc.replace("2 | |", "2 | 4 |").replace("3 | |", "3 | 7 |"))
        check(undo, doc)
    print("Formula editing, abort, installation, iteration and CRLF passed", flush=True)

    with editor(path, "| a | b |\n| c | d |\n") as (send, check):
        send(b"\x06\x06\x00\x0e" + b"\x06" * 4 + mx("org-table-copy-region"), b"Table rectangle copied")
        check(mx("org-table-paste-rectangle"), "| a | b |   |\n| c | a | b |\n|   | c | d |\n")
        check(undo, "| a | b |\n| c | d |\n")
    csv = 'a,b\n1,"two, 2"\n3,"a""b"\n'
    with editor(path, csv) as (send, check):
        table = '| a | b      |\n| 1 | two, 2 |\n| 3 | a"b    |\n'
        check(b"\x00\x1b>\x03|", table)
        export = Path(t) / "result.csv"
        send(mx("org-table-export") + str(export).encode() + b"\r", b"Table exported")
        assert export.read_text() == csv
        check(undo, csv)
    print("Table rectangles, CSV quoting, export and undo passed")

    doc = "| 2 |   |\n| 4 |   |\n#+TBLFM: $2=$1*3\n"
    marked = "| # | 2 |   |\n|   | 4 |   |\n#+TBLFM: $3=$2*3\n"
    with editor(path, doc) as (send, check):
        check(b"\x03#", marked)
        check(b"\t", marked.replace("| 2 |   |", "| 2 | 6 |"))
        check(undo + undo, doc)
    suffix = "#+TBLFM: $2=$1+1\n"
    with editor(path, doc + suffix) as (send, check):
        check(b"\x1b>\x10\x03\x03", doc.replace("| 2 |   |", "| 2 | 3 |").replace("| 4 |   |", "| 4 | 5 |") + suffix)
        check(undo, doc + suffix)
    doc = "| <3>      | n |\n| abcdefgh | 2 |\nnext\n"
    with editor(path, doc) as (send, check):
        send(mx("org-table-shrink"), "abc…".encode())
        send(mx("org-table-expand"), b"Table widths updated")
        send(b"\x03}", b"@2$2")
        send(b"\x03}", b"Table coordinates off")
        send(mx("org-table-goto-column") + b"2\r\x03?", b"Field @1$2")
        check(mx("org-table-end-of-field") + b"!", doc.replace("| n |", "| n! |"))
        check(undo, doc)
    print("Marked auto calculation, stacked formulas, column widths and coordinates passed")

    doc = '| 3 | 4 |   |\n#+TBLFM: $3=@1$1+1\n'
    with editor(path, doc) as (send, check):
        send(b"\x03'", b"Edit formulas.")
        send(b"\x06" * 4 + b"\x03?", b"Field @1$1 = 3")
        send(b"\x1b[1;2C", b"Reference @1$2")
        send(b"\x03\x12", b"C&=B1+1")
        send(b"\x15\x03\x03", b"Formulas applied")
        check(b"", doc.replace("4 |   |", "4 | 5 |").replace("@1$1", "@1$2"))
        check(undo, doc)
    print("Reference lookup, shifting, conversion and guarded finish passed")
