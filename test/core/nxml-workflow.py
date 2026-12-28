# SPDX-License-Identifier: GPL-3.0-or-later
"""Edit XML with the installed optional package and native undo history."""
from pathlib import Path
from tempfile import TemporaryDirectory
from editor_pty import editor, undo


def mx(name):
    return b"\x1bx" + name.encode() + b"\r"


profile = """(import (cf extensions))
(register-bundled-package! 'nxml-tools)
(register-bundled-package! 'imenu-list)
(mode-set-key! 'xml "C-c x w" 'nxml-wrap-region)
(mode-set-key! 'xml "C-c x r" 'nxml-rename-element)
"""
rename = mx("nxml-rename-element")
wrap = mx("nxml-wrap-region")
mark = mx("nxml-mark-element")
with TemporaryDirectory(prefix="Rev XML ") as d:
    path = Path(d) / "文件.xml"
    src = "<root>\r\n<页 n='😀>'>text<页/></页>\r\n</root>"
    with editor(path, src, profile) as (send, check):
        send(mx("imenu-list"), b"*Imenu*")
        send(b"", b"1:1  <root>")
        send(b"", "2:1    <页>".encode())
        send(b"no", b"Showing source")
        send(b"\r", b"Visited definition")
        check(rename + "节\r".encode(), src.replace("<页 ", "<节 ").replace("</页>", "</节>"))
        check(undo, src)
        send(rename + b"2bad\r", b"Invalid XML element name")
        send(mark, b"Selected XML")
        send(wrap, b"Element name")
        send(b"\x07", b"cancelled")
        check(wrap + b"group\r", src.replace("<页 ", "<group><页 ").replace("</页>", "</页></group>"))
        check(undo, src)

    with editor(path, "<a>AB</a>", profile) as (send, check):
        # Limit the accessible text to AB. Only the wrapper belongs
        # inside the restriction. A rename cannot edit the hidden pair.
        send(b"\x06" * 3 + b"\x00\x06\x06\x18nn", b"C-x n w to widen")
        send(b"\x1b<\x03xr", b"Widen to include")
        # The narrowing and failed rename preserve the mark at the start.
        check(b"\x1b>\x03xwi\r\x18nw", "<a><i>AB</i></a>")
        check(undo, "<a>AB</a>")

    with editor(path, "<a><b></a>", profile) as (send, check):
        send(rename, b"Incomplete or mismatched XML")
        check(b"\x06" * 6 + mx("nxml-finish-element"), "<a><b></b></a>")
        check(undo, "<a><b></a>")

    # An explicit profile index continues to win over element names.
    custom = profile + """(mode-default! 'xml 'imenu-create-index-function
                            (lambda (s) '((3 . "custom name"))))"""
    with editor(path, "<r>text</r>", custom) as (send, check):
        send(mx("imenu-list"), b"1:4  custom name")
        send(b"\r", b"Visited definition")
        check(b"!", "<r>!text</r>")
print("XML navigation, profile overrides, narrowing and undo passed")
