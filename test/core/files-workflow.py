# SPDX-License-Identifier: GPL-3.0-or-later
"""Real disk changes, background reloads and byte-exact encoding."""
from pathlib import Path
from tempfile import TemporaryDirectory
from editor_pty import editor, save, undo, redo, cancel

def mx(name):
    return b"\x1bx" + name.encode() + b"\r"

visit = b"\x18\x06"
codec = b"\x18\r"
end = b"\x1b>"
with TemporaryDirectory() as tmp:
    root=Path(tmp)
    path,other=root/"one.txt",root/"two.txt"
    other.write_text("second")
    with editor(path, "keep same") as (send, check):
        send(b"\x00\x06\x06" + mx("revert-buffer"), b"Disk contents verified")
        path.write_text("keep new")
        send(mx("revert-buffer"), b"Reverted one.txt")
        send(b"\x18\x18", b"Mark is inactive")
        check(b"!", "ke!ep new")
    with editor(path,"original") as (send,check):
        path.write_text("disk")
        send(mx("revert-buffer"), b"Reverted one.txt")
        check(undo, "original")
        check(redo, "disk")
        send(b"changed" + mx("revert-buffer"), b"Discard unsaved edits")
        send(b"no\r", b"Buffer kept")
        check(b"", "changeddisk")
        send(b"discard" + mx("revert-buffer")+b"yes\r", b"Reverted one.txt")
        check(undo, "changeddiscarddisk")
    with editor(path,"original") as (send,check):
        send(mx("auto-revert-mode"), b"Auto Revert on")
        path.write_text("fresh")
        send(b"",b"Auto-reverted one.txt", 7)
        send(b"local" + end,b"1:11")
        path.write_text("conflict")
        send(save, b"changed on disk")
        assert path.read_text()=="conflict"
        send(mx("revert-buffer")+b"yes\r", b"Reverted one.txt")
        check(undo, "localfresh")
    with editor(path,"one") as (send,check):
        send(visit+bytes(other)+b"\r"+mx("global-auto-revert-mode"), b"Global Auto Revert on")
        path.write_text("background")
        send(b"", b"Auto-reverted one.txt",7)
        check(b"!", "!second",other)
        check(b"\x18b\r"+end+b"!", "background!")
    with editor(path,"one") as (send,check):
        send(b"x\x18\x16"+bytes(other)+b"\r",b"Discard unsaved edits")
        send(b"no\r",b"Buffer kept")
        check(b"", "xone")
        send(b"\x18\x16"+bytes(other)+b"\r", b"Visited alternate file")
        check(b"*", "*!second",other)
        assert path.read_text()=="xone"
    for name,s in [("gbk","简体中文"), ("gb18030","中文😀"), ("big5","繁體中文"),
                   ("shift_jis","日本語"), ("utf-16le","🌿"), ("cp1252","café")]:
        other.write_bytes((s+"\r\n").encode(name))
        with editor(path,"other") as (send,check):
            send(codec+b"\x06"+name.encode()+b"\r"+bytes(other)+b"\r", b"Opened as")
            send(b"!"+save,b"Saved")
            assert other.read_bytes()==("!"+s+"\r\n").encode(name), (name,other.read_bytes())
            send(codec+b"futf-8\r", b"Write as UTF-8")
            check(b"", "!"+s+"\r\n",other)
    with editor(path,"中文") as (send,check):
        send(codec+b"fcp1252\r", b"Cannot convert")
        assert path.read_text()=="中文"
        send(codec+b"fgbk\r"+save, b"Saved")
        assert path.read_bytes()=="中文".encode("gbk")
        path.write_bytes("新文件".encode("gbk"))
        send(mx("revert-buffer"), b"Reverted one.txt")
        send(end+b"!"+save,b"Saved")
        assert path.read_bytes()=="新文件!".encode("gbk")

    # A file deleted on disk is written back with exclusive creation.
    # Read-only files and a second hard link are refused; core.emacs
    # covers the symlink refusal.
    import os
    with editor(path, "text") as (send, check):
        path.unlink()
        send(b"!"+save, b"Saved")
        assert path.read_text()=="!text"
        path.unlink()
        path.write_text("replaced")
        send(b"?"+save, b"changed on disk")
        assert path.read_text()=="replaced"
        path.unlink()
        check(b"", "!?text")
    with editor(path, "keep") as (send, check):
        os.chmod(path, 0o444)
        send(b"X"+save, b"need a writable")
        assert path.read_text()=="keep"
        os.chmod(path, 0o644)
        check(b"", "Xkeep")
        pair = root/"pair.txt"
        os.link(path, pair)
        send(b"Y"+save, b"need a writable")
        assert pair.read_text()=="Xkeep"
        pair.unlink()
        check(b"", "XYkeep")

    buffers=b"\x18\x02"
    state=str(root/"state")
    file3=root/"test.scm"
    file3.write_text("(a)")
    other.write_text("second")
    with editor(path,"first",CHEZ_EDITOR_STATE=state) as (send,check):
        send(b"A" + visit+bytes(other)+b"\rB"+visit+bytes(file3)+b"\r;"+buffers,b"Buffers 4 (opened)")
        send(b"*", b"3 marked")
        send(b"G", b"(mode)")
        send(b"%text\r", b"Buffers 2 (mode)  2 marked")
        send(b"Fnotes\r", b"Filter saved")
        send(b"S", b"Saved 2 buffers")
        assert path.read_text()=="Afirst" and other.read_text()=="Bsecond" and file3.read_text()=="(a)"
        send(b".", b"Buffers 4 (mode)  1 marked")
        send(b"D", b"Discard unsaved edits")
        send(b"no\r",b"Cancelled")
        send(b"S", b"Saved 1 buffer")
        assert file3.read_text()==";(a)"
        send(b"q",b"Previous buffer")
    with editor(path,"other",CHEZ_EDITOR_STATE=state) as (send,check):
        send(visit+bytes(file3)+b"\r"+mx("ibuffer")+b"Lnotes\r",b"Buffers 1 (opened)")
        send(b"dx",b"Closed 1 buffer")
        send(b".",b"Buffers 2 (opened)")
        send(b"q",b"Previous buffer")
        check(b"!", ";!(a)",file3)

    frame=b"\x185"
    with editor(path,"abc") as (send,check):
        send(b"\x06"+frame+b"2",b"Frame 2")
        check(b"X"+frame+b"oY","aYXbc")
        send(frame+b"0", b"Closed frame 1")
        check(b"Z","aYXZbc")
        send(frame+b"0",b"Only one frame")
    other.write_text("other")
    with editor(path,"main") as (send,check):
        send(frame+b"f"+bytes(other)+b"\r",b"Frame 2")
        check(end+b"!", "other!",other)
        send(b"\x182"+frame+b"o",b"Frame 1")
        check(b"?", "?main")
        send(frame+b"2"+frame+b"1",b"Closed other frames")
        send(frame+b"o",b"Only one frame")
        check(b"!", "?!main")

    # The tab bar hides views, not their selection markers. An edit
    # before both endpoints must move both even in a hidden split.
    tab = b"\x18t"
    with editor(path,"abcdef") as (send,check):
        send(b"\x06"+tab+b"2", b"New project tab")
        check(end+b"X"+tab+b"oY", "aYbcdefX")
        check(tab+b"oZ", "aYbcdefXZ")
    with editor(path,"abcdef") as (send,check):
        send(b"\x182\x18o"+end+b"\x02\x00\x02\x02\x18o"+tab+b"2", b"New project tab")
        check(b"!"+tab+b"o\x18o\x17", "!abcf")
    with editor(path,"abcdef", CHEZ_EDITOR_STATE=state) as (send,check):
        # Leave "bc" selected in the hidden tab across a restart.
        send(b"\x06\x00\x06\x06"+tab+b"2\x07"+end+mx("desktop-save"), b"Desktop saved")
    with editor(path,"abcdef", CHEZ_EDITOR_STATE=state) as (send,check):
        send(mx("desktop-read"), b"Desktop restored")
        check(b"X"+tab+b"o\x17Y", "aYdefX")
        send(mx("desktop-remove"), b"Saved desktop removed")

    # Restore two real documents, mirrored panes and independent point
    # and mark after a complete editor restart. Desktop stores no text.
    with editor(path, "abcdefgh", CHEZ_EDITOR_STATE=state) as (send,check):
        send(b"\x06\x182\x18o"+end+frame+b"f"+bytes(other)+b"\r", b"Frame 2")
        send(b"\x06\x00\x06\x06"+mx("desktop-save"), b"Desktop saved   2 frames")
    stored = root/"state"/"desktop"/"data"
    assert "abcdefgh" not in stored.read_text() and "other!" not in stored.read_text()
    with editor(path,"abcdefgh",CHEZ_EDITOR_STATE=state) as (send,check):
        send(mx("desktop-read"), b"Desktop restored   2 frames")
        check(b"\x17", "oer!", other)
        check(frame+b"oX\x18oY", "aYbcdefghX")
        send(mx("desktop-remove"), b"Saved desktop removed")
        send(mx("desktop-read"), b"No saved desktop")
    with editor(path,"hello",CHEZ_EDITOR_STATE=state) as (send,check):
        send(b"\x06\x18t2"+mx("desktop-save-mode"), b"Desktop Save mode on")
    with editor(path,"hello",CHEZ_EDITOR_STATE=state) as (send,check):
        send(mx("desktop-read"), b"Desktop restored")
        send(b"\x18to", b"Tab switched")
        check(b"\x1b>!", "hello!")
