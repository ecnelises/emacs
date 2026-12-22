# SPDX-License-Identifier: GPL-3.0-or-later
"""Column summaries, dynamic blocks, and editable property grids."""
import difflib
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
from editor_pty import editor, save, undo, scheme
from org_upstream import mx, upstream

project = """* TODO [#A] All [0/2] :team:
:PROPERTIES:
:Owner: primary
:ID: project-1
:END:
** DONE Make one :work:
SCHEDULED: <2026-12-22 Tue> DEADLINE: <2026-12-23 Wed 12:00>
:PROPERTIES:
:Owner: Amy
:Cost: 2
:Effort: 1:20
:Vote: [X]
:END:
** TODO 乙
:PROPERTIES:
:Cost: 4
:Effort: 0:40
:Vote: [ ]
:END:
** Empty
* TODO Third
"""
formats = [
    "",
    ':format "%ITEM %TODO %PRIORITY %TAGS %ALLTAGS %Owner"',
    ':format "%ITEM %Owner %Cost{+} %Effort{:} %Vote{X/}" :indent t :hlines 1',
    ':format "%ITEM %Cost{mean} %Cost{min} %Cost{max} %Cost{$} %Effort{:mean} %Vote{X%} %Vote{X}"',
    ':format "%ITEM %Cost{+;%.2f} %Effort{:} %Vote{X}" :vlines t',
    ':format "%ITEM %Cost{+}" :skip-empty-rows t',
    ':format "%ITEM %SCHEDULED %DEADLINE" :maxlevel 2 :exclude-tags ("work")',
    ':format "%ITEM %TODO %Effort" :match "+team-work/TODO" :hlines t',
    ':format "%ITEM %Cost{+} %Effort{:}" :maxlevel 1',
    ':format "%ITEM %Owner" :match "OWNER=\\"Amy\\""',
    ':format "%ITEM %Effort{:min} %Effort{:max} %Effort{@mean}"',
    ':format "%ITEM %Vote{X/}" :match "+work" :link t',
]
def block(options, ident="global"):
    return f"#+BEGIN: columnview :id {ident} {options}\nOld\n#+END:\n"


with TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    path = root / "columns.org"
    raw = "".join(map(block, formats)) + project
    with editor(path, raw) as (send, check):
        send(mx("org-update-all-dblocks") + save, b"Saved")
        got = path.read_text()
        assert "Old" not in got and "| All" in got and "[1/2]" in got and "6.00" in got
        assert "1:00" in got and "6 |" in got and "[50%]" in got
        assert "乙" in got and "2:00" in got and "[2026-12-22 Tue]" not in got.split("#+END:")[6]
        check(undo, raw)
    if "ORG_SOURCE" in os.environ:
        expected = upstream(root, raw, f"""
          (setq buffer-file-name {json.dumps(str(path))})
          (require 'org-colview) (org-update-all-dblocks) (princ (buffer-string))""")
        assert expected == got, "".join(difflib.unified_diff(expected.splitlines(True), got.splitlines(True)))
        print(f"{len(formats)} full columnview tables match GNU Org 9.8.13")

    outline = b"\x03\x18"
    values = '#+PROPERTY: Owner_ALL Amy "Betty Bee" Carl\n* Test\n:PROPERTIES:\n:Owner: Amy\n:END:\n'
    with editor(path, values) as (send, check):
        send(b"\x13:Owner:\r\x1b[1;2C", b"OWNER set to Betty Bee")
        check(b"", values.replace(":Owner: Amy", ":Owner:    Betty Bee"))
        send(b"\x1b[1;2D", b"OWNER set to Amy")
        check(b"", values.replace(":Owner: Amy", ":Owner:    Amy"))
        send(b"\x03\x03DJava\r", b"Property not found")
        send(mx("org-delete-property-globally") + b"Owner\ryes\r", b"Deleted 1 properties")
        check(b"", values[:values.index(":PROPERTIES:")])
    with editor(path, "* One\n* Two\n") as (send, check):
        send(outline + b"PSize: 12pt\r", b"Property set")
        send(b"\x1b>\x15" + outline + b"P", b"Property set")
        check(b"", "* One\n:PROPERTIES:\n:SIZE: 12pt\n:END:\n* Two\n:PROPERTIES:\n:SIZE: 12pt\n:END:\n")
        send(mx("org-delete-property-globally") + b"SIZE\ryes\r", b"Deleted 2 properties")
        check(b"", "* One\n* Two\n")
    computed = "#+COLUMNS: %ITEM %Cost{+}\n" + project.replace(":Owner: primary", ":Owner: primary\n:Cost: 99")
    with editor(path, computed) as (send, check):
        send(b"\x13:Cost:\r" + mx("org-compute-property-at-point"), b"Computed 1 properties")
        check(b"", computed.replace("Cost: 99", "Cost: 6"))
        check(undo, computed)
    print("Allowed values, property actions, repeated pairs, global delete and recompute passed")

    grid = outline + b"\x03"
    live = ('#+COLUMNS: %12ITEM %TODO %Cost{+} %Owner %Effort{:} %Vote{X/} %SCHEDULED\n'
            '#+PROPERTY: Owner_ALL Amy "Betty Bee" Carl\n' + project)
    with editor(path, live) as (send, check):
        send(grid, b"Org Columns")
        send(b"\t\tv", b"COST: 6 (computed)")
        send(b"e", b"Computed value")
        send(b"\x0ev", b"COST: 2")
        send(b"e8\r", b"Org Columns")
        send(b"\x10v", b"COST: 12 (computed)")
        send(b"\x0e\tnv", b"OWNER: Betty Bee")
        send(b"\t\tpv", b"VOTE: [ ]")
        send(b"\tnv", b"SCHEDULED: <2026-12-23 Wed>")
        send(save, b"Saved")
        expected = live.replace(":Cost: 2", ":Cost: 8").replace("Owner: Amy", "Owner: Betty Bee")
        expected = expected.replace(":Vote: [X]", ":Vote: [ ]").replace("2026-12-22 Tue", "2026-12-23 Wed")
        assert path.read_text() == expected, path.read_text()
        send(b"q", b"Columns closed")
        check(undo * 4, live)
    print("Editable columns, summary protection, property cycles, dates, save and undo passed")

    with editor(path, live) as (send, check):
        send(b"\x03at" + grid, b"Owner")
        send(b"", b"primary")
        send(grid, b"[undated]  TODO")
        send(b"q", b"Cancelled")
    with editor(path, live) as (send, check):
        send(grid + b"\x0e\x0ev", "ITEM: 乙".encode())
        send(b"\t\tv", b"COST: 4")
        send(b"\x1b[1;3A", b"Org Columns")
        send(b"v", b"COST: 4")
        send(b"\t\te1:10\r", b"Org Columns")
        send(b"\x10v", b"EFFORT: 2:30 (computed)")
        send(b"\r", b"Org heading")
        first, second, last = live.index("** DONE"), live.index("** TODO"), live.index("** Empty")
        check(b"", live[:first] + live[second:last].replace("0:40", "1:10") + live[first:second] + live[last:])
        check(undo * 2, live)
    with editor(path, "#+COLUMNS: %ITEM %TODO\n* TODO Work\n** TODO Test\n") as (send, check):
        send(grid + b"\x0e", b"Org Columns")
        send(b"eNew title\r", b"New title")
        send(b"t", b"DONE")
        send(b">", b"** New title  ")
        send(mx("org-columns-new") + b"%6SIZE(Pts){+}\r", b"Pts")
        send(b"e32\rv", b"SIZE: 32")
        send(b"q", b"Columns closed")
        check(b"", "#+COLUMNS: %13ITEM %6SIZE(Pts){+} %TODO\n* TODO Work\n** DONE New title\n:PROPERTIES:\n:SIZE: 32\n:END:\n")
    with editor(path, live) as (send, check):
        switch = b"\x18b"
        send(grid + switch + b"columns.org\r", b"1/2")
        send(b"\x1b>fresh\n" + switch + b"*Org Columns*\r", b"2/2")
        send(b"e", b"Source changed. Press g")
        send(b"gv", b"ITEM: All")
        send(b"q", b"Columns closed")
        check(b"", live + "fresh\n")
    print("Agenda columns, row moves, CJK cells, format edits and stale source guard passed")

    # A local block uses its nearest COLUMNS ancestor, an explicit ID limits
    # a report to that subtree, and cross-file reads require a known source.
    notes = '* Tree\n:PROPERTIES:\n:COLUMNS: %ITEM %Cost{+}\n:ID: chosen\n:END:\n'
    local = (notes + "** One\n:PROPERTIES:\n:Cost: 8\n:END:\n" + block("", "local")
             + "** Two\n:PROPERTIES:\n:Cost: 6\n:END:\n* Outside\n")
    with editor(path, local.replace("\n", "\r\n")) as (send, check):
        send(mx("org-update-all-dblocks") + save, b"Saved")
        table = path.read_text().split("#+BEGIN:")[1].split("#+END:")[0]
        assert "| Tree" in table and "14 |" in table and "Outside" not in table
        assert b"\n" not in path.read_bytes().replace(b"\r\n", b"")
    other = root / "org" / "other.org"
    other.parent.mkdir()
    other.write_text(notes + "** Detail\n:PROPERTIES:\n:Cost: 7\n:END:\n* Unrelated\n")
    raw = block("", '"chosen"') + block(':format "%ITEM"', '"file:org/other.org"')
    with editor(path, raw) as (send, check):
        send(mx("org-update-all-dblocks") + save, b"Saved")
        text = path.read_text()
        assert text.count("Detail") == 2 and text.count("Unrelated") == 1 and "7 |" in text
        check(undo, raw)
    raw = block(':format "%ITEM %VALUE{+;%.1000000f}"') + project
    with editor(path, raw) as (send, check):
        send(mx("org-update-all-dblocks"), b"Unsupported table format")
        check(b"", raw)
    print("ID, subtree, CRLF, file scope and bounded column formats passed")

    links = "#+COLUMNS: %ITEM %Link %Check{X}\n* Start\n:PROPERTIES:\n:Link: [[*End][go]]\n:Check: [X]\n:END:\n** Hidden\n* End\n"
    with editor(path, links) as (send, check):
        send(grid + b"o\x0ev", b"ITEM: End")
        send(b"c\x10v", b"ITEM: Hidden")
        send(b"\x10\t\t\x03\x03v", b"CHECK: [ ]")
        send(b"\x1b[Z\x03\x0f", b"Org heading")
        check(b"\x05 here", links.replace(":Check: [X]", ":Check: [ ]").replace("* End\n", "* End here\n"))
    print("Column content, overview, checkbox and link dispatch passed")
