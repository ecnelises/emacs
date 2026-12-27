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
    edit("", b"\x1b\rnew", "- new")
    edit("> * [ ] ", end + b"\r", "> ")
    edit("~~~~\n~~~\n- [x] example", end + b"\rnext", "~~~~\n~~~\n- [x] example\nnext")
    front = ("---\r\ntitle: A long title\r\n# ignored\r\n"
             "drafts:\r\n- [ ] not a task\r\n...\r\n"
             "<!--\r\n## hidden\r\n- [x] another\r\n-->\r\n"
             "<pre>\r\n# sample\r\n- [ ] code\r\n</pre>\r\n")
    visible = "# Visible\r\n- [ ] work\r\n"
    edit(front + visible, all_text + toggle, front + visible.replace("[ ]", "[x]"))
    edit(front + visible, next_heading + b"!", front + "!" + visible)
    edit(front + visible, b"\x0e" * 4 + b"\x05\rvalue",
         front.replace("a task", "a task\r\nvalue") + visible)
    with editor(root / "metadata.md", front + visible) as (send, check):
        send(cc + b"\x131", b"Inside a literal Markdown block")
        check(b"", front + visible)
    edit("---\n# First\n\nBody\n", next_heading + b"!", "---\n!# First\n\nBody\n")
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
    edit(source, next_heading + b"\x1b[1;3C", source.replace("## Child ##", "### Child ###"))
    edit(source, b"\x1b[1;4C",
         source.replace("=====", "-----").replace("## Child ##", "### Child ###")
         .replace("### Leaf", "#### Leaf").replace("## Next", "### Next"))
    edit("# Title\nfirst second", b"\x0e\x1b[1;3C\x1b[1;4CX", "# Title\nfirstX")
    edit("~~~\n# literal\n~~~", b"\x0e\x1b[1;3C!", "~~~\n# literal!\n~~~")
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

    style = cc + b"\x13"
    edit("标题\r\nbody", style + b"2", "## 标题\r\nbody")
    edit("Title\r\n=====\r\nBody", b"\x153" + style + b"h", "### Title\r\nBody")
    edit("Title\r\n=====\r\nBody", b"\x0e" + style + b"2", "## Title\r\nBody")
    edit("title", style + b"iabc", "*abc*title")
    edit("old", all_text + style + b"s!", "~~old~~!")
    edit("**new**", all_text + style + b"b", "new")
    edit("  new  \r\n", all_text + style + b"b", "  **new**  \r\n")
    edit("`one` and two", all_text + style + b"c", "`` `one` and two ``")
    edit("x`y", all_text + style + b"c", "``x`y``")
    edit("中文[tag]", all_text + style + b"lfile name.md\r", r"[中文\[tag\]](<file name.md>)")
    edit("", style + b"Iimg(1).png\rtext", r"![text](img\(1\).png)")
    code = "(display \"```\")\r\n"
    with editor(root / "demo.md", code) as (_, check):
        check(all_text + style + b"Cscheme\r", "````scheme\r\n" + code + "````\r\n")
        check(undo, code)
    edit("", style + b"Cracket\r(+ 1)", "```racket\n(+ 1)\n```")
    with editor(root / "code.md", "~~~\ntext\n~~~") as (send, check):
        send(b"\x0e" + style + b"1", b"Inside a code block")
        check(b"!", "~~~\n!text\n~~~")
