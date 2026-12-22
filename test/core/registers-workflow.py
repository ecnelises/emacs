# SPDX-License-Identifier: GPL-3.0-or-later
"""Real key chords, exact saved bytes, persistence and cancellation."""
from pathlib import Path
from tempfile import TemporaryDirectory
from editor_pty import editor, save, undo, redo, cancel

def mx(name):
    return b"\x1bx" + name.encode() + b"\r"

r, first, end = b"\x18r", b"\x1b<", b"\x1b>"
with TemporaryDirectory() as tmp:
    root=Path(tmp)
    path, other = root/"a.txt",root/"b.txt"
    other.write_text("other")
    with editor(path,"abc") as (send,check):
        send(b"\x18\x06" + bytes(other) + b"\r\x18b\r\x182", b"C-x o other pane")
        check(b"A\x18oB\x181", "BAabc")
        check(undo + redo, "BAabc")
        check(b"\x18i"+bytes(other)+b"\r", "BotherAabc")
    with editor(path,"abc") as (send,check):
        send(b"A\x18\x06"+bytes(other)+b"\rB\x18s", b"Save file")
        send(b"d", b"Line 1")
        send(b"ny", b"Saved 1 buffer")
        assert path.read_text()=="abc" and other.read_text()=="Bother"
        send(b"\x18sq", b"Saved 0 buffers")
        send(b"\x18s!", b"Saved 1 buffer")
        assert path.read_text()=="Aabc"
    with editor(path,"abcde\na\n12345\n") as (send,check):
        block=b"\x06\x06\x00\x0e\x0e\x06\x06"
        check(block+r+b"k","abe\na\n125\n")
        check(first+b"\x06\x06"+r+b"y","abcde\na   \n12345\n")
        check(undo+undo+first+block+r+b"tZ\r","abZe\na Z\n12Z5\n")
        check(undo+first+block+r+b"c","ab  e\na\n12  5\n")
        check(undo+first+block+r+b"o","ab  cde\na\n12  345\n")
        check(undo+first+block+r+b"N","ab1 cde\na 2 \n123 345\n")
    with editor(path,"甲A!\r\n乙B!\r\n") as (send,check):
        check(b"\x06\x18 \x0e\x06\x17","甲!\r\n乙!\r\n")
        check(first+b"\x06"+r+b"y","甲A!\r\n乙B!\r\n")
    with editor(path,"ax\n\ty\naz") as (send,check):
        check(b"\x06\x00\x0e\x0e\x06"+r+b"t!\r","a!\n !      y\na!")
    with editor(path,"ab\ncd\nef") as (send,check):
        check(b"\x00\x0e\x06"+r+b"k"+end+b"\x01\x06"+r+b"y", "b\nd\neaf\n c")
        check(undo+end+r+b"y","b\nd\nefa\n  c")
    with editor(path,"abcdef") as (send,check):
        check(b"\x06\x06"+r+b" a"+first+b"X"+r+b"ja!", "Xab!cdef")
        check(first+b"\x00\x06\x06"+r+b"sb"+end+r+b"ib", "Xab!cdefXa")
        check(end+b"\x153"+r+b"nc"+r+b"+c"+r+b"ic","Xab!cdefXa4")
        send(r+b"ww\x183"+r+b"jw", b"Restored window configuration")
    # Keep marks between disjoint edits through a grouped insert,
    # undo and redo. The blank area before the tags changes separately.
    for history, title in [(b"", "ABCDxxEF!GH"), (undo, "ABCDEF!GH"), (undo+redo, "ABCDxxEF!GH")]:
        settings = "(import (cf extensions)) (set-default! 'org-tags-column 20)"
        with editor(root/"marks.org", "* ABCDEFGH          :tag:\n", settings) as (send,check):
            check(b"\x06"*8+r+b" a\x02\x02xx"+history+r+b"ja!",
                  ("* "+title).ljust(20)+":tag:\n")
    state=str(root/"state")
    with editor(path,"abcdef",CHEZ_EDITOR_STATE=state) as (send,check):
        send(b"\x06\x06"+r+"m任务\r".encode(),b"Bookmark set")
        check(end+r+"b任务\r!".encode(), "ab!cdef")
    with editor(path,"abcdef",CHEZ_EDITOR_STATE=state) as (send,check):
        send(mx("bookmark-rename")+"\r工作\r".encode(),b"Renamed bookmark")
        check(end+r+"l工作\r?".encode(),"ab?cdef")
        send(mx("bookmark-delete")+b"\r",b"Deleted bookmark")
        send(r+b"b",b"No bookmarks")
print("Selective saves, mirror splits, rectangles, registers and persistent bookmarks passed")
