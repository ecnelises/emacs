# SPDX-License-Identifier: GPL-3.0-or-later
"""Drive Markdown mode through its real keymap, including mixed line endings."""
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, undo, redo


def mx(name):
    return b"\x1bx" + name.encode() + b"\r"


cc, all_text, end = b"\x03", b"\x18h", b"\x1b>"
next_heading, previous = cc + b"\x0e", cc + b"\x10"
parent, sibling, back = cc + b"\x15", cc + b"\x06", cc + b"\x02"
toggle = cc + b"\x03"
with TemporaryDirectory() as tmp:
    root = Path(tmp)

    def edit(source, keys, expected):
        with editor(root / "notes.md", source) as (_, check):
            check(keys, expected)

    edit("> 09) [x] first\r\n", b"\x05\rnext", "> 09) [x] first\r\n> 10) [ ] next\r\n")
    edit("plain", end + b"\x1b\rnew", "plain\n- new")
    edit("> * [ ] ", end + b"\r", "> ")
    edit("~~~~\n~~~\n- [x] example", end + b"\rnext", "~~~~\n~~~\n- [x] example\nnext")
    with editor(root / "tasks.txt", "- note") as (_, check):
        check(mx("gfm-mode") + toggle, "- [ ] note")
        check(cc + b"\x18\x02", "- [x] note")
        check(undo, "- [ ] note")
        check(redo + end + b"\rnext", "- [x] note\n- [ ] next")

    source = ("Title\r\n=====\r\nbody\r\n## Child ##\r\ntext\r\n"
              "~~~md\r\n# hidden\r\n~~~\r\n### Leaf\r\n## Next\r\n# Other")
    edit(source, next_heading + b"!", source.replace("## Child", "!## Child"))
    edit(source, next_heading * 2 + parent + sibling + b"!", source.replace("## Next", "!## Next"))
    edit(source, b"\x153" + next_heading + back + b"!", source.replace("## Child", "!## Child"))
    edit(source, end + previous + b"!", source.replace("## Next", "!## Next"))
    edit(source, next_heading + cc + b"@!", "Title\r\n=====\r\nbody\r\n!## Next\r\n# Other")
    edit(source, next_heading + mx("markdown-promote") + b"!",
         source.replace("## Child ##", "!# Child #"))
    with editor(root / "style.mdown", source) as (_, check):
        changed = source.replace("=====", "-----").replace("## Child ##", "### Child ###")
        changed = changed.replace("### Leaf", "#### Leaf").replace("## Next", "### Next")
        check(mx("markdown-demote-subtree"), changed)
        check(undo, source)
        check(redo + mx("markdown-demote"), changed.replace("Title\r\n-----", "### Title"))
    with editor(root / "limit.md", "# Title\n###### Deep\n") as (send, check):
        send(mx("markdown-demote-subtree"), b"between 1 and 6")
        check(b"!", "!# Title\n###### Deep\n")

    tasks = "1. [ ] foo\r\n   - [X] bar\r\n~~~\n- [ ] hidden\n~~~\n> + [ ] 中文\n"
    with editor(root / "tasks.md", tasks) as (_, check):
        checked = tasks.replace("[ ] foo", "[x] foo").replace("[X]", "[x]").replace("[ ] 中文", "[x] 中文")
        check(all_text + toggle, checked)
        check(undo, tasks)
        check(all_text + toggle + toggle, tasks.replace("[X]", "[ ]"))
    with editor(root / "code.md", "~~~\n- [ ] data\n~~~") as (send, check):
        send(b"\x0e" + toggle, b"outside code")
        check(b"!", "~~~\n!- [ ] data\n~~~")
