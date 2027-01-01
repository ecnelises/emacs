# SPDX-License-Identifier: GPL-3.0-or-later
"""Drive the Scheme command loop with real PTY bytes, without Emacs."""
import contextlib
import fcntl
import os
from pathlib import Path
import pty
import select
import shutil
import struct
import subprocess
import sys
import tempfile
import termios
import time

from chez_source import source_command, startup_timeout

embedded = sys.argv[1] == "--embedded"
startup_limit = 3 if embedded else 15
if embedded:
    chez = Path(sys.argv[2]).resolve()
    scheme = Path(sys.argv[3]).resolve()
    command = [chez, "-nw"]
    # Never use a developer's interactive profile in a regression.
    os.environ["XDG_CONFIG_HOME"] = "/nonexistent"
elif sys.argv[1] == "--package":
    bundle = Path(sys.argv[2]).resolve()
    command = [bundle / "chez-edit", "tty"]
    scheme = bundle / "scheme"
    chez = bundle / "chez"
else:
    chez = sys.argv[1]
    cache, scheme, command = source_command(sys.argv[1:])


class Screen:
    def __init__(self, master):
        self.master = master
        self.pending = b""

    def resize(self, rows, cols):
        fcntl.ioctl(self.master, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))

    def send(self, data):
        while data:
            data = data[os.write(self.master, data):]

    def reload(self, expected=b"Reloaded Scheme profile", tail=b""):
        # Both hosts compile the Scheme profile again. Use the warm
        # launch budget, including the slow builder setting, for reload
        # only. The command following the reload keeps its own deadline.
        self.send(prefix + b"R" + tail)
        self.expect(expected, startup_timeout(command, startup_limit))

    def expect(self, marker, seconds=3):
        deadline = time.monotonic() + seconds
        while marker not in self.pending:
            if not select.select([self.master], [], [], max(0, deadline - time.monotonic()))[0]:
                raise AssertionError((marker, self.pending[-800:]))
            self.pending += os.read(self.master, 65536)
        result, self.pending = self.pending.split(marker, 1)
        return result


@contextlib.contextmanager
def editor(*paths, crash=False, greeting=b"C-x C-s save", launch=None, env=None):
    master, slave = pty.openpty()
    try:
        tty = Screen(master)
        tty.resize(12, 90)
        original = termios.tcgetattr(slave)
        timeout = startup_timeout(launch or command, startup_limit)
        with subprocess.Popen([*(launch or command), *paths], stdin=slave, stdout=slave,
                              stderr=slave, env=env) as child:
            try:
                tty.expect(greeting, timeout)
                yield tty
                if crash:
                    child.kill()
                    child.wait(timeout=2)
                    return
                tty.expect(b"\x1b[?1049l")
                assert child.wait(timeout=2) == 0
                restored = termios.tcgetattr(slave)
                # The kernel may mark pending input for reprocessing on
                # returning from raw mode to canonical mode.
                for flags in (original, restored):
                    flags[3] &= ~getattr(termios, "PENDIN", 0)
                assert restored == original
            finally:
                if child.poll() is None:
                    child.kill()
    finally:
        os.close(slave)
        os.close(master)


save = b"\x18\x13"
quit_keys = b"\x18\x03"
prefix = b"\x03,"
with tempfile.TemporaryDirectory() as tmp:
    os.environ["HOME"] = tmp  # Keep the default ~/org agenda out of this fixture.
    os.environ.pop("CHEZ_EDITOR_PROFILE", None)
    os.environ["CHEZ_EDITOR_STATE"] = str(Path(tmp, "state"))
    path = Path(tmp, "kitty.txt")
    path.write_text("")
    env = dict(os.environ, TERM="xterm-kitty")
    env.pop("REV_EMACS_KITTY_KEYBOARD", None)
    env.pop("REV_EMACS_SYNC_OUTPUT", None)
    begin, end = b"\x1b[?2026h", b"\x1b[?2026l"
    with editor(path, greeting=b"\x1b[>1u", env=env) as tty:
        tty.expect(begin)
        assert b"C-x C-s save" in tty.expect(end)
        tty.send(b"abc\x1b[97;5uX\x1b[120;5u\x1b[115;5u")
        tty.expect(b"Saved")
        tty.expect(end)
        assert path.read_text() == "Xabc"
        tty.send(b"\x1b[120;3u")
        tty.expect(begin)
        assert b"M-x" in tty.expect(end)
        tty.send(b"\x1b[103;5u")
        tty.expect(end)
        tty.send(b"\x1b[120;5u\x1b[99;5u")
        tty.expect(b"\x1b[<u")
    with editor(path, greeting=begin, env=env) as tty:
        tty.expect(end)
        tty.resize(24, 80)
        tty.send(b"\x1b[99;5u\x1b[119;2u")  # C-c W from Kitty send-key
        tty.expect(b"Workbench")
        frame = tty.expect(end)
        assert b"\x1b[7;1H\x1b[2K    \x1b[7ma  Agenda" in frame, frame
        assert b"Recent Files" in frame and b"Projects" in frame
        tty.send(b"\t")
        tty.expect(b"\x1b[7mo  Open TODOs")
        tty.expect(end)
        # Reflow from three columns to two and back to four. The action
        # under point must survive even if its screen coordinates change.
        for rows, cols, line in ((16, 55, 4), (40, 140, 7)):
            tty.resize(rows, cols)
            tty.expect(b"Workbench")
            frame = tty.expect(end)
            assert f"\x1b[{line};1H".encode() in frame
            assert b"\x1b[7mo  Open TODOs" in frame and b"Git" in frame, frame
            if cols == 140:
                second_row = frame.partition(b"\x1b[9;1H\x1b[2K")[2].split(b"\x1b[2K", 1)[0]
                assert b"Capture" in second_row, frame
        tty.send(b"f")
        tty.expect(b"Find file:")
        tty.send(b"\x07q" + quit_keys)
    env.update(REV_EMACS_KITTY_KEYBOARD="0", REV_EMACS_SYNC_OUTPUT="0")
    with editor(path, greeting=b"\x1b[?1049h", env=env) as tty:
        first = tty.expect(b"C-x C-s save")
        assert begin not in first and b"\x1b[>1u" not in first
        tty.send(quit_keys)
    # One red BGR pixel plus row padding. Keep the text under the
    # sample available when its row becomes the editing line.
    image = Path(tmp, "pixel.bmp")
    image.write_bytes(struct.pack("<2sIHHIIiiHHIIiiII", b"BM", 58, 0, 0, 54, 40, 1, 1,
                                  1, 24, 0, 4, 0, 0, 0, 0) + b"\0\0\xff\0")
    for protocol in ("off", "kitty", "sixel"):
        org = Path(tmp, f"preview-{protocol}.org")
        org.write_text("#+STARTUP: inlineimages\n[[file:pixel.bmp]]\n")
        opts = dict(env, REV_EMACS_TTY_GRAPHICS=protocol, REV_EMACS_SYNC_OUTPUT="1")
        opts.pop("TMUX", None)
        with editor(org, greeting=begin, env=opts) as tty:
            frame = tty.expect(end)
            assert b"pixel.bmp" in frame
            if protocol == "kitty":
                assert b"\x1b_Ga=T,q=2,f=24,s=24,v=6,i=" in frame and b"/wAA" * 144 in frame, frame
            elif protocol == "sixel":
                assert b"\x1bP0;1;0q" in frame and b"#4;2;100;0;0" + b"~" * 24 in frame, frame
            else:
                assert b"\x1b_G" not in frame and b"\x1bP" not in frame
            preview = {"kitty": b"\x1b_Ga=T", "sixel": b"\x1bP0;1;0q"}.get(protocol)
            if preview:
                for size in ((20, 70), (32, 110)):
                    tty.resize(*size)
                    frame = tty.expect(end)
                    assert begin in frame and b"pixel.bmp" in frame and preview in frame, frame
            tty.send(b"\x0e")
            edit = tty.expect(end)
            assert b"\x1b[2K" in edit and b"\x1b_Ga=T" not in edit and b"\x1bP" not in edit, edit
            if protocol == "kitty":
                assert b"\x1b_Ga=d,d=I," in edit, edit
            if preview:
                tty.send(b"\x10")
                restored = tty.expect(end)
                assert begin in restored and preview in restored and b"pixel.bmp" in restored, restored
            tty.send(quit_keys)
    # tmux forwards SIXEL before releasing synchronized text. An EL in
    # that buffered text would wipe the image from the attached client.
    org = Path(tmp, "preview-sixel.org")
    opts = dict(env, REV_EMACS_TTY_GRAPHICS="sixel", REV_EMACS_SYNC_OUTPUT="1", TMUX="fixture")
    with editor(org, greeting=begin, env=opts) as tty:
        def expect_sample(col):
            frame = tty.expect(end)
            assert b"pixel.bmp" in frame and b"\x1bP" not in frame, frame
            sample = tty.expect(b"\x1b\\\x1b8")
            assert sample.startswith(f"\x1b7\x1b[2;{col}H\x1bP0;1;0q".encode()), sample
        expect_sample(84)
        tty.resize(20, 70)
        expect_sample(64)
        tty.send(b"\x05")  # Move on the first line. Do not resend row two.
        tty.expect(end)
        tty.send(b"\x0e")
        edit = tty.expect(end)
        assert b"\x1bP" not in edit and b"\x1b[2K" in edit, edit
        tty.send(b"\x10")
        expect_sample(64)
        tty.send(quit_keys)
    if embedded and sys.platform != "darwin":
        # Simulate a login over SSH even on a developer's desktop.
        env = dict(os.environ, GDK_BACKEND="x11")
        for name in ("DISPLAY", "WAYLAND_DISPLAY"):
            env.pop(name, None)
        with editor(launch=[chez, "-Q"], env=env) as tty:
            tty.send(quit_keys)
    if embedded and (scheme / "tty.fasl").is_file():
        # A relocated build uses its compiled front end while the sources
        # are unchanged. An edited entry script must immediately take over.
        local = Path(tmp, "local editor")
        root = local / "share/chez-emacs"
        shutil.copytree(scheme, root)
        launch = [shutil.copy2(chez, local / "revemacs"), "-Q", "-nw"]
        script = root / "tty.scm"
        compiled = (root / "tty.fasl").stat().st_mtime_ns
        script.write_text('(display "edited entry") (exit)\n')
        os.utime(script, ns=(compiled, compiled - 1_000_000_000))
        with editor(launch=launch) as tty:
            tty.send(quit_keys)
        os.utime(script, ns=(compiled, compiled + 1_000_000_000))
        result = subprocess.run(launch, capture_output=True, timeout=startup_timeout(launch, startup_limit),
                                check=True)
        assert result.stdout == b"edited entry", result
        shutil.rmtree(local)
    # One descriptor supplies nested prefixes, live key help and M-x.
    profile = Path(tmp, "my-keys.scm")
    source = Path(tmp, "keys.txt")
    source.write_text("test")
    base = (scheme / "init.scm").read_text().replace("(profile-serve", """
(import (cf registry))
(define-command my-up
  (title "Uppercase here") (keys "C-c j j") (group "Tools")
  (run (ctx) (ctx 'call "upcase")))
(profile-serve""").replace("(append (org-commands)", "(append (list my-up) (org-commands)")
    profile.write_text(base)
    os.environ["CHEZ_EDITOR_PROFILE"] = str(profile)
    with editor(source) as tty:
        tty.send(b"\x03j?")
        tty.expect(b"my-up")
        tty.send(b"\r" + save)
        tty.expect(b"Saved")
        profile.write_text(base.replace("C-c j j", "C-x p"))
        tty.reload(b"Conflicting prefix C-x p in C-x p ")
        # Both registration orders diagnose the shorter prefix. Change
        # the suffix so terminal damage tracking repaints the message.
        for keys, suffix in (('"C-c j" "C-c j j"', b'j'), ('"C-c j k" "C-c j"', b'k')):
            profile.write_text(base.replace('"C-c j j"', keys))
            tty.reload(b"Conflicting prefix C-c j in C-c j " + suffix)
        tty.send(b"\x05a\x03jj" + save + quit_keys)
    assert source.read_text() == "TESTA"
    del os.environ["CHEZ_EDITOR_PROFILE"]

    # A directory snapshot, split history, tabs and focus share no buffers
    # of their own. Opening a sidebar file in a second tab preserves edits.
    sibling = Path(tmp, "sidebar-file.txt")
    sibling.write_text("here")
    with editor(source) as tty:
        tty.send(b"\x182\x18t2")
        tty.expect(b"New project tab")
        tty.send(b"\x03;b")
        tty.expect(b"sidebar-file.txt")
        tty.send(b"\x03;jsidebar-file\r")
        tty.expect(b"Opened sidebar-file")
        tty.send(b"\x05!\x03;f")
        tty.expect(b"Focus on")
        tty.send(b"\x03;b")
        tty.expect(b"Sidebar closed")
        tty.send(b"\x18to")
        tty.expect(b"Tab switched")
        tty.send(b"\x18t0")
        tty.expect(b"Tab closed")
        tty.send(save + quit_keys)
    assert sibling.read_text() == "here!"
    assert source.read_text() == "TESTA"

    # Unload the optional packages as a group, keep document state and
    # verify PageDown/Up stay within the buffer when its viewport changes.
    paging = Path(tmp, "paging.txt")
    paging.write_text("line\n" * 30)
    config_body = (scheme / "init.scm").read_text()
    profile.write_text(config_body.replace("(define workbench-enabled? #t)",
                                           "(define workbench-enabled? #f)"))
    os.environ["CHEZ_EDITOR_PROFILE"] = str(profile)
    with editor(paging) as tty:
        tty.send(b"\x03W")
        tty.expect(b"Unbound key C-c W")
        tty.send(b"\x1b[6~X\x1b[5~\x01Y" + save)
        tty.expect(b"Saved")
        profile.write_text(config_body)
        tty.reload()
        tty.send(b"\x03W")
        tty.expect(b"Workbench")
        tty.send(b"\x07" + quit_keys)
    del os.environ["CHEZ_EDITOR_PROFILE"]
    assert paging.read_text() == "Y" + "line\n" * 8 + "X" + "line\n" * 22

    # Workspace operations retain stable ids past the former 16-document
    # limit. A saved layout contains paths only and can outlive the session.
    roots = [Path(tmp, name) for name in ("Alpha", "Beta")]
    for directory in roots:
        (directory / ".git").mkdir(parents=True)
    many = [roots[i // 20] / f"{i}.txt" for i in range(24)]
    for path in many:
        path.write_text("seed")
    with editor(*many) as tty:
        tty.send(prefix + b"rseed\rword\ryes\r")
        tty.expect(b"24 matches")
        tty.send(b"\x1f\x1b\x1f\x15\x18s")
        tty.expect(b"Saved")
        tty.send(b"\x01\x183\x05\x03ws\x01A\x18oB\x18oC\x18o" + save)
        tty.expect(b"Saved")
        tty.send(b"\x03wS")
        tty.expect(b"Window layout saved")
        tty.send(b"\x03wd\x03wu")
        tty.expect(b"Window layout restored")
        tty.send(b"\x03wr\x03wp\r")
        tty.expect(b"Project switched")
        tty.send(b"\x03wp\r")
        tty.expect(b"Project switched")
        tty.send(b"\x18o")
        tty.expect(b"Other pane")
        tty.send(quit_keys)
    assert many[0].read_text() == "CAwordB"
    assert all(path.read_text() == "word" for path in many[1:])
    with editor(many[0]) as tty:
        tty.send(b"\x03wR")
        tty.expect(b"Window layout restored")
        for _ in range(3):
            tty.send(b"\x07\x18o")
            tty.expect(b"Other pane")
        tty.send(quit_keys)
    print("Large workspace, recursive splits, layout history and project switching passed")

    os.environ["SHELL"] = "/bin/sh"
    with editor(many[0], many[-1]) as tty:
        tty.send(b"\x18pcsleep 4; echo FIRST\r")
        tty.expect(b"compile running on disk")
        tty.send(b"\x03t")
        tty.expect(b"Terminal   C-] editor")
        tty.send(b"v=Alpha; echo $$ > first; printf 'first-%s\\n' ready\r")
        tty.expect(b"first-ready")
        tty.send(b"\x1d\x18\x1b[C\x18pcecho SECOND\r")
        tty.expect(b"compile exited 0")
        tty.send(b"\x18pO")
        tty.expect(b"SECOND")
        tty.send(b"\x07\x03t")
        tty.expect(b"Terminal   C-] editor")
        tty.send(b"echo $$ > second; printf 'second-%s\\n' ready\r")
        tty.expect(b"second-ready")
        tty.send(b"\x1d\x18\x1b[C\x18pK")
        tty.expect(b"Job stopped")
        tty.send(b"\x03t")
        tty.expect(b"Terminal   C-] editor")
        tty.send(b'printf "resumed-%s\\n" "$v"\r')
        tty.expect(b"resumed-Alpha")
        tty.send(b"\x1d" + quit_keys)
    assert (roots[0] / "first").read_bytes() != (roots[1] / "second").read_bytes()
    print("Concurrent project builds and independent terminal sessions passed")

    example = roots[0] / "main.py"
    api = roots[0] / "api.py"
    example.write_text("squar")
    api.write_text("# 😀 def square_no\n\ndef square(n):\n    return n * n\n")
    with editor(example) as tty:
        tty.send(b"\x05\x1b/\x1b.")
        tty.expect(b"definition  1")
        tty.send(b"\x1bgi")
        tty.expect(b"square")
        tty.send(b"\x07\x1b,")
        tty.expect(b"Previous location")
        tty.send(save + quit_keys)
    assert example.read_text() == "square"
    grammar_dir = os.environ.get("EMACS_TEST_GRAMMAR_DIR")
    if grammar_dir and list(Path(grammar_dir).glob("libtree-sitter-python.*")):
        os.environ["CHEZ_EDITOR_GRAMMARS"] = grammar_dir
        with editor(api) as tty:
            tty.send(b"\x03li")
            tty.expect(b"Tree-sitter python   1 definitions")
            tty.send(b"\x01)\x03li")
            tty.expect(b"Syntax error")
            tty.send(b"\x1f\x03li")
            tty.expect(b"No syntax issues")
            tty.send(quit_keys)
        del os.environ["CHEZ_EDITOR_GRAMMARS"]
        print("Incremental Tree-sitter Python parse, diagnostic and undo passed")

    # No shell interpolation even with hostile-looking names. The process
    # receives unsaved edits, and a failed formatter cannot publish stdout.
    code = roots[0] / "O'Hara $(echo hi).c"
    code.write_text("int ok(){return 1;}")
    if shutil.which("clang-format"):
        with editor(code) as tty:
            tty.send(b"\x05\x03lf")
            tty.expect(b"Formatted with clang-format")
            assert code.read_text() == "int ok(){return 1;}"
            tty.send(b"\x1f" + save)
            tty.expect(b"Saved")
            assert code.read_text() == "int ok(){return 1;}"
            tty.send(b"\x1b\x1f" + save + quit_keys)
        assert "int ok() { return 1; }" in code.read_text()
        region = roots[0] / "region.cpp"
        region.write_text("int  first=1;\nint  middle=2;\nint  last=3;\n")
        with editor(region) as tty:
            tty.send(b"\x0e\x00\x05\x03lG")
            tty.expect(b"Formatted with clang-format")
            tty.send(save + quit_keys)
        assert region.read_text() == "int  first=1;\nint middle = 2;\nint  last=3;\n"
        print("clang-format buffer, selected lines, undo and redo passed")
    config = Path(tmp, "format.scm")
    config.write_text((scheme / "init.scm").read_text() + """
(editor-formatter! 'c "/bin/sh" "-c" "cat; echo BAD; exit 9")
""")
    os.environ["CHEZ_EDITOR_PROFILE"] = str(config)
    original = code.read_text()
    with editor(code) as tty:
        tty.send(b"\x01A\x03lf")
        tty.expect(b"exited 9")
        tty.send(save + quit_keys)
    assert code.read_text() == "A" + original
    del os.environ["CHEZ_EDITOR_PROFILE"]

    if shutil.which("clangd"):
        unit = roots[0] / "hello 中文.c"
        unit.write_text("int square(int v) { return v*v; }\nint main() { /*😀*/ return square(1); }\n")
        with editor(unit) as tty:
            tty.send(b"\x03ls")
            tty.expect(b"clangd ready")
            tty.send(b"\x03ln")
            tty.expect(b"No server diagnostics")
            tty.send(b"\x0e\x01\x13square\r\x02\x03l.")
            tty.expect(b"Server definition")
            tty.send(b"\x03lh")
            tty.expect(b"square")
            tty.send(b"\x1b,\x07\x01BAD\x03ln")
            tty.expect(b"Unknown type name")
            tty.send(b"\x1f\x03lr")
            tty.expect(b"clangd ready")
            tty.send(b"\x03ln")
            tty.expect(b"No server diagnostics")
            tty.send(b"\x07\x01\x13square\r\x07\x7f\x03l/")
            tty.expect(b"Completed")
            tty.send(b"\x1f\x1f\x03lk")
            tty.expect(b"Language server stopped")
            tty.send(quit_keys)
        print("clangd UTF-16 navigation, live diagnostics, undo and reconnect passed")

    mixed = Path(tmp, "混排.txt")
    mixed.write_text("")
    with editor(mixed) as tty:
        tty.send("中👩‍💻e\u0301".encode())
        tty.expect(b"\x1b[1;6H")
        tty.send(b"\x02\x7f")
        tty.expect(b"\x1b[1;3H")
        tty.send(b"\x06\x7f" + save + quit_keys)
    assert mixed.read_text() == "中"
    with editor(api) as tty:
        tty.send(b"\x03;T")
        tty.expect(b"\x1b[38;5;204mdef")
        tty.expect(b"Theme lacold-rainbow-dark")
        tty.send(b"\x1b[59;5un")
        tty.expect(b"Line numbers off")
        tty.send(b"\x03;s")
        tty.expect(b"Syntax colors off")
        tty.send(b"\x03;T")
        tty.expect(b"Theme lacold-rainbow-light")
        tty.send(quit_keys)
    print("Chinese, combining characters, emoji clusters, theme and gutter passed")

    # Workbench vertical integration. Include duplicate names, a target
    # beyond the display limit and a directory unrelated to the launch cwd.
    tree = Path(tmp, "project 中文")
    source_dir = tree / "z-source"
    source_dir.mkdir(parents=True)
    (tree / ".chez-project").touch()
    (tree / "foo").mkdir()
    for j in range(208):
        (tree / "foo" / f"junk{j}.txt").touch()
    home = tree / "start.txt"
    home.write_text("needle outside\n")
    dest = source_dir / "蓝色Widget.scm"
    dest.write_text("needle inside\n")
    hidden = source_dir / ".hidden.txt"
    hidden.write_text("hidden\n")
    (tree / "foo" / dest.name).write_text("wrong\n")
    (source_dir / "alias").symlink_to(home)
    os.mkfifo(source_dir / "pipe")
    with editor(home) as tty:
        tty.send(b"\x03f")
        tty.expect(b"Files 1/213")
        tty.send("蓝wdgt !foo".encode())
        tty.expect(b"Files 1/1")
        tty.send(b"\r")
        tty.expect(("Opened " + dest.name).encode())
        tty.send(b"\x18pGneedle\r")
        tty.expect(b"directory-search  1")
        tty.send(b"EDIT" + save)
        tty.expect(b"Saved")
        tty.send(b"\x18\x0a(")
        tty.expect(b" B  ")
        tty.send(b"slargest\r")
        tty.expect(b"Dired   ")
        tty.send(b"./.hidden")
        tty.expect(b"0/0")
        tty.send(b"\x07./.hidden\r\r")
        tty.expect(b"Opened .hidden.txt")
        tty.send(b"\x18\x0a^/start.txt\r\r")
        tty.expect(b"Opened start.txt")
        tty.send(b"\x1b,")
        tty.expect(b"Previous location")
        tty.send(b"\x03W/action project file\r")
        tty.expect(b"Files 1/")
        tty.send(b"junk207\r")
        tty.expect(b"Opened junk207.txt")
        tty.send(b"\x03W/buffer hidden\r")
        tty.expect(b"Buffer")
        tty.send(b"!" + save + quit_keys)
    assert hidden.read_text() == "!hidden\n" and dest.read_text() == "EDIT inside\n"
    assert (tree / "foo" / dest.name).read_text() == "wrong\n"
    with editor(home) as tty:
        tty.send(b"\x18pfjunk133")
        tty.expect(b"Files 1/1 ")
        (tree / "foo" / "junk133.txt").rename(tree / "moved")
        tty.send(b"\r")
        tty.expect(b"File unavailable")
        tty.send(b"\x03W/recent hidden\r")
        tty.expect(b"Opened recent file")
        tty.send(b"\x03W/project ")
        tty.expect(b"Workbench 1/")
        tty.send(b"\x07q" + quit_keys)
    assert not (tree / "foo" / "junk133.txt").exists()
    # Refilter the same project snapshot below the first page of matches.
    hits = tree / "many.txt"
    hits.write_text("match old\n" * 240 + "match distinct\n")
    with editor(home) as tty:
        tty.send(b"\x1bsrmatch\r")
        tty.expect(b"search  241 1/241")
        tty.send(b"distinct !old")
        tty.expect(b"1/1  Filter: distinct !old")
        tty.send(b"\rMATCH" + save + quit_keys)
    assert hits.read_text() == "match old\n" * 240 + "MATCH distinct\n"
    notes = tree / "notes.org"
    config = tree / ".profile.scm"
    original_profile = (scheme / "init.scm").read_text()
    config.write_text(original_profile.replace("(workbench-commands)", '(workbench-commands "'
                                               + str(notes) + '")'))
    os.environ["CHEZ_EDITOR_PROFILE"] = str(config)
    with editor(home) as tty:
        tty.send(b"\x03n\x03oPlan\r" + save)
        tty.expect(b"Saved")
        # C-j keeps the match selected. Start at BOL for each search.
        tty.send(b"\x01\x13Plan\n\x03c\x07\x01\x13TODO\n\x03c")
        tty.expect(b"Copied")
        tty.expect(b"Copied")
        config.write_text(original_profile + "\n(kill-ring-limit! 1)\n")
        tty.reload(tail=b"\x03n")
        tty.expect(b"Unbound key C-c n")
        tty.send(b"\x03y")
        tty.expect(b"Kill ring 1/1")
        tty.send(b"\x07" + quit_keys)
    del os.environ["CHEZ_EDITOR_PROFILE"]
    assert notes.read_text() == "* TODO Plan\n"
    if embedded:
        # No external finder, listing tool, Git, Chez binary or shell is
        # available through PATH. Git should fail only when requested.
        empty_bin = tree / "empty-bin"
        empty_bin.mkdir()
        (tree / ".git").mkdir()
        (tree / ".git" / "HEAD").write_text("ref: refs/heads/main\n")
        previous_path = os.environ["PATH"]
        os.environ["PATH"] = str(empty_bin)
        try:
            with editor(home) as tty:
                tty.send(b"\x03g")
                tty.expect(b"Cannot start Git")
                # A failed membership query must not broaden a search.
                tty.send(b"\x1bsrdistinct\r")
                tty.expect(b"Cannot start Git")
                # Exercise native traversal in the .chez-project fixture.
                (tree / ".git" / "HEAD").unlink()
                tty.send(b"\x03W/action project file\rntorg\r")
                tty.expect(b"Opened notes.org")
                tty.send(b"\x18\x0a/start.txt\r\r")
                tty.expect(b"Opened start.txt")
                tty.send(b"\x1bsrdistinct\r")
                tty.expect(b"search  1")
                tty.send(b"\x1b," + quit_keys)
        finally:
            os.environ["PATH"] = previous_path
        print("Embedded Workbench navigation without external tools passed")
    print("Workbench file picker, directory, recent history and project search passed")
    # Copy through both sets of keys, replace a previous yank once, then
    # ensure moving away and back no longer arms the original span.
    clips = Path(tmp, "clips.txt")
    scratch = Path(tmp, "paste.txt")
    clips.write_text("alpha\n蓝色😀\n")
    scratch.write_text("!")
    with editor(clips, scratch) as tty:
        tty.send(b"\x13alpha\n\x03c")
        tty.expect(b"Copied")
        tty.send(b"\x07\x13" + "蓝色😀".encode() + b"\n\x03x")
        tty.expect(b"Cut")
        tty.send(b"\x1f\x18\x1b[C\x03v\x1by")
        tty.expect(b"Kill ring 1/2")
        tty.send(b"ALPHA\r")
        tty.expect(b"Yanked")
        tty.send(save)
        tty.expect(b"Saved")
        assert scratch.read_text() == "alpha!"
        tty.send(b"\x1f" + save)
        tty.expect(b"Saved")
        assert scratch.read_text() == "蓝色😀!"
        tty.send(b"\x01\x19\x02\x06\x03y" + "蓝色".encode() + b"\r" + save)
        tty.expect(b"Saved")
        assert scratch.read_text() == "alpha蓝色😀蓝色😀!"
        tty.send(b"\x1by\x07")
        tty.expect(b"Cancelled")
        tty.send(b"\x1bxkill-ring-clear\r\x1by")
        tty.expect(b"Kill ring empty")
        tty.send(quit_keys)
    assert clips.read_text() == "alpha\n蓝色😀\n"
    with editor(clips) as tty:
        tty.send(b"\x1by")
        tty.expect(b"Kill ring empty")
        tty.send(b"\x10\x10\x01\x0b\x0b\x19" + save)
        tty.expect(b"Saved")
        tty.send(b"\x1b[200~pasted\x1b[201~\x1by")
        tty.expect(b"Kill ring 1/2")
        tty.send(b"alpha\r")
        tty.expect(b"Yanked")
        tty.send(b"\x1f\x1f" + save + quit_keys)
    assert clips.read_text() == "alpha\n蓝色😀\n"
    print("Workbench kill ring, replacement, undo, session isolation and line kills passed")
    # No developer repository, hooks or identity are involved in this test.
    if shutil.which("git"):
        repo = Path(tmp, "repo ' $(test) 中文")
        repo.mkdir()

        def git(*args):
            env = {key: value for key, value in os.environ.items() if not key.startswith("GIT_")}
            env.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1")
            return subprocess.check_output(
                ["git", "-c", "user.name=Editor", "-c", "user.email=test@example.invalid",
                 "-c", "core.hooksPath=" + os.devnull, *args], cwd=repo, env=env)

        git("init", "-q")
        git("symbolic-ref", "HEAD", "refs/heads/workbench")
        anchor = repo / "anchor.scm"
        anchor.write_text(";; unchanged\n")
        modified = repo / "-change [abc] $.txt"
        modified.write_text("first\noriginal\n")
        (repo / "old name.txt").write_text("rename\n")
        (repo / "remove.txt").write_text("delete\n")
        git("add", "--", ".")
        git("commit", "-qm", "Fixture")
        with editor(anchor) as tty:
            tty.send(b"\x03g")
            tty.expect(b"Git clean  workbench")
            tty.send(quit_keys)
        git("mv", "old name.txt", "new name.txt")
        (repo / "remove.txt").unlink()
        extra = repo / "new\n文件.txt"
        extra.write_text("untracked\n")
        modified.write_text("first\nindexed\n")
        git("add", "--", modified.name)
        modified.write_text("first\ncurrent 😀\n")
        # Exercise both output streams while retaining a live build.
        index = repo / ".git" / "index"
        original_index = index.read_bytes()
        with editor(anchor) as tty:
            tty.send(b"\x18pcsleep 3\r")
            tty.expect(b"compile running")
            tty.send(b"\x03W/git status\r")
            tty.expect(b"Git workbench 1/4")
            tty.send(b"modified\rindex\r")
            tty.expect(b"+indexed")
            tty.send(b"\r\x03gchange\rworktree\r")
            tty.expect(b"+current")
            tty.send(b"current\r")
            tty.expect(b"Git change")
            tty.send(b"!" + save)
            tty.expect(b"Saved")
            tty.send(b"\x1b,\x18pK")
            tty.expect(b"stopped")
            tty.send(b"\x03grenamed old name\ropen\r")
            tty.expect(b"Opened new name.txt")
            tty.send(b"\x03guntracked\ropen\r")
            tty.expect(b"untracked")
            tty.send(b"\x03gdeleted\rworktree\r")
            tty.expect(b"-delete")
            tty.send(b"\x07" + quit_keys)
        assert modified.read_text() == "first\n!current 😀\n"
        assert extra.read_text() == "untracked\n" and not (repo / "remove.txt").exists()
        with editor(anchor) as tty:
            tty.send(b"\x03gchange\rworktree\r")
            tty.expect(b"+!current")
            modified.write_text("external change\n")
            tty.send(b"current\r")
            tty.expect(b"File changed")
            tty.send(quit_keys)
        assert modified.read_text() == "external change\n" and index.read_bytes() == original_index
        print("Workbench Git status, literal paths, concurrent build and diff checks passed")
    # End Workbench
    # Org operations must preserve the original newlines and ignore examples.
    note = Path(tmp, "tasks.org")
    note.write_bytes(("* 工作 [1/2]\r\n- [x] first\r\n2) [@start:3] [-] second\r\n"
                      "#+begin_src text\r\n* example\r\n- [ ] ignored\r\n#+end_src\r\n"
                      "** TODO child [0%]\r\n  + [ ] nested\r\n* Later\r\n").encode())
    original = note.read_bytes()
    with editor(note) as tty:
        tty.send(b"\x0e\x0e\x03\x03")
        tty.expect(b"Checked")
        tty.send(b"\x1f" + save)
        tty.expect(b"Saved")
        assert note.read_bytes() == original
        tty.send(b"\x1b\x1f\x03\x14")
        tty.expect(b"TODO")
        tty.send(b"\x13ignored\r\x03\x03")
        # C-c C-c inside a source block delegates to Babel. This text
        # example has no executor and must never toggle its literal box.
        tty.expect(b"Unsupported block language")
        tty.send(b"\x13nested\r\x1bxorg-toggle-checkbox\r")
        tty.expect(b"Checked")
        tty.send(b"\x03\x14")
        tty.expect(b"DONE")
        tty.send(prefix + b"m\x18nn\x03\x03")
        tty.expect(b"Widen the Org buffer first")
        tty.send(b"\x18nw\x03o" + "整理算法".encode() + b"\r" + save + quit_keys)
    assert note.read_bytes() == (original.replace("* 工作 [1/2]".encode(), "* TODO 工作 [1/1]".encode())
                                 .replace(b"[-] second", b"[X] second")
                                 .replace(b"TODO child [0%]", b"DONE child [100%]")
                                 .replace(b"[ ] nested", b"[X] nested") + "* TODO 整理算法\r\n".encode())

    source = Path(tmp, "work.org")
    archive = Path(tmp, "archive.org")
    original = ("* 工作\n** Backend\n*** DONE Port\nCLOSED: [2026-03-09]\n"
                ":PROPERTIES:\n:ID: abc\n:PATH: stale\n:END:\n"
                "**** 子项\n#+begin_src text\n* example\n#+end_src\n** Keep\n").encode()
    source.write_bytes(original)
    previous = b"* 2026\n** 2026 March\n*** earlier\n** 2026 May\n* 2027\n"
    archive.write_bytes(previous)
    with editor(source, archive) as tty:
        tty.send(b"\x13Port\r\x03\x18$")
        tty.expect(b"Destination is already open")
        tty.send(quit_keys)
    with editor(source) as tty:
        tty.send(b"\x13Port\r\x03\x18$no\r")
        tty.expect(b"Cancelled")
        assert archive.read_bytes() == previous
        tty.send(b"\x03\x18$")
        tty.expect(b"2026 March? Type yes")
        archive.write_bytes(b"other writer")
        tty.send(b"yes\r")
        tty.expect(b"file changed on disk")
        tty.send(save)
        tty.expect(b"Saved")
        assert source.read_bytes() == original and archive.read_bytes() == b"other writer"
        archive.write_bytes(previous)
        tty.send(b"\x03\x18$yes\r")
        tty.expect(b"Archived to 2026 March")
        assert source.read_bytes() == original
        archived = ("*** DONE Port\nCLOSED: [2026-03-09]\n:PROPERTIES:\n:ID: abc\n"
                    ":PATH: 工作/Backend\n:END:\n**** 子项\n#+begin_src text\n* example\n#+end_src\n").encode()
        assert archive.read_bytes() == previous.replace(b"** 2026 May", archived + b"** 2026 May")
        tty.send(b"\x1f\x03\x18$")
        tty.expect(b"Identical subtree already archived")
        tty.send(b"\x1b\x1f" + save + quit_keys)
    assert source.read_bytes() == "* 工作\n** Backend\n** Keep\n".encode()
    # After-command vetoes run before the archive is published. Changing a
    # package on reload replaces its keys without touching the open document.
    opts = Path(tmp, "packages.scm")
    base = (scheme / "init.scm").read_text()
    profile_with_archive = base.replace('(org-commands)', '(org-commands "log.org")')
    opts.write_text(profile_with_archive + """
(command-hook! 'after-command
  (lambda (name path point)
    (when (equal? name "org-archive-subtree-by-month") (error 'test "Reject archive"))))
""")
    os.environ["CHEZ_EDITOR_PROFILE"] = str(opts)
    source.write_bytes(b"* First\nDEADLINE: <2024-12-11>\n** Child\n* Next")
    with editor(source) as tty:
        tty.send(b"\x01\x03\x18$yes\r")
        tty.expect(b"Reject archive")
        assert not Path(tmp, "log.org").exists()
        opts.write_text(base.replace('(org-commands)', "'()"))
        tty.reload(tail=b"\x03$")
        tty.expect(b"Unbound key C-c $")
        opts.write_text(profile_with_archive)
        tty.reload(tail=b"\x03\x18$yes\r")
        tty.expect(b"Archived to 2024 December")
        tty.send(save + quit_keys)
    del os.environ["CHEZ_EDITOR_PROFILE"]
    assert source.read_bytes() == b"* Next"
    assert Path(tmp, "log.org").read_bytes() == (
        b"* 2024\n** 2024 December\n*** First\nDEADLINE: <2024-12-11>\n"
        b":PROPERTIES:\n:PATH: \n:END:\n**** Child\n")

    calls = Path(tmp, "lookup.scm")
    agenda = Path(tmp, "lookup.org")
    calls.write_text("😀\n(define (square n) (* n n))\nalpha βeta old\nALPHA βeta\n")
    agenda.write_text("* TODO 测试\n文档\n** DONE 编译\n*\tTODO\t编译\n* TODO\n* TODOish\n")
    with editor(calls, agenda) as tty:
        tty.send(b"\x1bsl")
        tty.expect(b"Lines 1/4")
        tty.send("βeta alpha !old".encode())
        tty.expect(b"Lines 1/1")
        tty.send(b"\r")
        tty.expect(b"4:1 ")
        tty.send(b"\x1bgiSQUARE\r")
        tty.expect(b"2:10 ")
        tty.send(b"\x1b,")
        tty.expect(b"4:1 ")
        tty.send(b"\x1bslzzzz")
        tty.expect(b"Lines 0/0")
        tty.send(b"\r\x15a")
        tty.expect(b"Lines 1/3")
        tty.send(b"\x07")
        tty.expect(b"Cancelled")
        tty.send(b"\x182\x03ao")
        tty.expect(b"Open TODOs 1/3")
        tty.send("编译".encode() + b"\r")
        tty.expect(b"Open TODOs 1/1")
        tty.send(b"\x01!"+save)
        tty.expect(b"Saved")
        tty.send(b"\x1bgiDONE\r")
        tty.expect(b"3:1 ")
        tty.send(b"\x1bsL" + "old βETA".encode() + b"\r")
        tty.expect(b"All lines")
        tty.send(b"?" + save)
        tty.expect(b"Saved")
        tty.send(b"\x03borg\r")
        tty.expect(b"Buffers")
        tty.send(b"\x1bxline multi consult\rlookup.scm ALPHA !old\r")
        tty.expect(b"4:1 ")
        tty.send(b"@" + save + quit_keys)
    assert calls.read_text() == "😀\n(define (square n) (* n n))\n?alpha βeta old\n@ALPHA βeta\n"
    assert agenda.read_text() == "* TODO 测试\n文档\n** DONE 编译\n!*\tTODO\t编译\n* TODO\n* TODOish\n"

    # Search counts are scoped by document identity, revision and narrowing.
    counter = Path(tmp, "count 😀.txt")
    counter.write_text("a a a")
    with editor(counter) as tty:
        tty.send(b"\x13a\r")
        tty.expect(b"Match 1/3")
        tty.send(b"\x13\n")
        tty.expect(b"Match 2/3")
        tty.send(b"\x18nn\x13\n")
        tty.expect(b"Match 1/1")
        tty.send(b"\x18nwX\x13\x13\r")
        tty.expect(b"Match 2/2")
        tty.send(b"\x1f\x1bxfind-next\ra\r")
        tty.expect(b"Match 3/3")
        tty.send(quit_keys)
    assert counter.read_bytes() == b"a a a"
    private = Path(os.environ["CHEZ_EDITOR_STATE"], "recent", "paths")
    assert private.stat().st_mode & 0o077 == 0
    assert private.read_text().splitlines()[0] == str(counter.resolve())
    with editor() as tty:
        tty.send(b"\x18\x12" + "😀 count".encode() + b"\r")
        tty.expect(b"Chez - 2/2")
        tty.send(b"\x01!" + save + quit_keys)
    assert counter.read_bytes() == b"!a a a"
    assert private.read_text().splitlines().count(str(counter.resolve())) == 1
    counter.rename(Path(tmp, "moved.txt"))
    with editor() as tty:
        tty.send(b"\x03b" + "count 😀".encode() + b"\r")
        tty.expect(b"File unavailable")
        tty.send(b"\x1bxrecentf-clear\ryes\r")
        tty.expect(b"History cleared")
        tty.send(quit_keys)
    assert private.read_bytes() == b"" and not counter.exists()
    opts.write_text(base + "\n(recent-files! 0)\n(anzu-mode! #f)\n")
    os.environ["CHEZ_EDITOR_PROFILE"] = str(opts)
    with editor(agenda) as tty:
        tty.send(b"\x13TODO\r")
        tty.expect(b"find-next")
        tty.send(quit_keys)
    del os.environ["CHEZ_EDITOR_PROFILE"]
    assert private.read_bytes() == b""

    a, b = Path(tmp, "a.txt"), Path(tmp, "b.txt")
    a.write_bytes(b"red  \r\nend")
    a.chmod(0o640)
    if sys.platform == "darwin":
        subprocess.run(["/usr/bin/xattr", "-w", "org.gnu.emacs.test", "preserve", a], check=True)
    b.write_bytes(b"red")
    with editor(a, b) as tty:
        tty.send(prefix + b"t" + prefix + b"d" + prefix + b"rred\rblue\ryes\r")
        tty.expect(b"3 matches")
        tty.send(b"\x1f\x1b\x1f" + save + b"\x18\x1b[C" + save)
        tty.expect(b"Saved")
        tty.expect(b"Saved")
        tty.send(quit_keys)
    assert a.read_bytes() == b"blue\r\nblue\r\nend"
    assert a.stat().st_mode & 0o777 == 0o640
    if sys.platform == "darwin":
        assert subprocess.check_output(["/usr/bin/xattr", "-p", "org.gnu.emacs.test", a]).strip() == b"preserve"
    assert b.read_bytes() == b"blue"

    with editor(a, b) as tty:
        tty.send(b"\x03w" + b"2")
        tty.expect(b"C-x o other pane")
        tty.send(prefix + b"g1\r\x05!\x18o\x01?" + save)
        tty.expect(b"?blue")
        tty.expect(b"Saved")
        tty.resize(4, 40)
        tty.expect(b"\x1b[3;1H")
        tty.send(b"\x18o\x181" + save + quit_keys)
    assert a.read_bytes() == b"blue!\r\nblue\r\nend"
    assert b.read_bytes() == b"?blue"

    new = Path(tmp, "draft.txt")
    with editor(new) as tty:
        tty.send(b"\xe4")
        time.sleep(0.02)
        tty.send(b"\xb8\xad")
        tty.expect(b"\x1b[1;3H")
        tty.send(b"\rabc\x01\x00\x1b[C\x1b[C")
        tty.expect(b"\x1b[7mab\x1b[0m")
        tty.send(b"Z\x05\x1b[200~\x18\x03\x1b[2J\x1b[20")
        time.sleep(0.02)
        tty.send(b"1~" + save)
        assert b"\x1b[2J" not in tty.expect(b"Saved")
        tty.resize(7, 36)
        tty.expect(b"\x1b[6;1H")
        tty.send(quit_keys)
    assert new.read_bytes() == "中\nZc".encode() + quit_keys + b"\x1b[2J"

    with editor(b) as tty:
        b.write_bytes(b"external")
        tty.send(b"X" + save)
        tty.expect(b"file changed on disk")
        tty.send(quit_keys + b"no\r" + quit_keys + b"yes\r")
    assert b.read_bytes() == b"external"
    assert not list(Path(tmp).glob("*.chez-*"))

    with editor(new) as tty:
        tty.send(prefix + b"g2\r\x05\x01\x7f" + save)
        tty.expect(b"Saved")
        tty.send(quit_keys)
    assert new.read_bytes() == "中Zc".encode() + quit_keys + b"\x1b[2J"

    symlink = Path(tmp, "link")
    symlink.symlink_to(b)
    with editor(symlink) as tty:
        tty.send(b"X" + save)
        tty.expect(b"regular file")
        tty.send(b"\x1f" + quit_keys)
    assert symlink.is_symlink() and b.read_bytes() == b"external"

    # Editing a long line should not echo the entire document.
    long_file = Path(tmp, "long")
    long_file.write_bytes(b"a" * 1000000)
    with editor(long_file) as tty:
        tty.send(b"\x05" + "中文".encode() + save)
        assert len(tty.expect(b"Saved")) < 4096
        tty.send(quit_keys)
    assert long_file.read_bytes() == b"a" * 1000000 + "中文".encode()

    # Find, cut, switch, yank, repeat search across wrap, copy and paste.
    a.write_bytes("left 中 right".encode())
    b.write_bytes(b"!")
    with editor(a, b) as tty:
        tty.send(b"\x13" + "中".encode() + b"\n\x17" + save + b"\x18\x1b[C\x19")
        tty.expect(b"Cut")
        tty.send(b"\x13\n\x1bw\x19" + save)
        tty.expect(b"Copied")
        tty.expect(b"Saved")
        tty.send(quit_keys)
    assert a.read_bytes() == b"left  right"
    assert b.read_bytes() == "中中!".encode()

    shared = Path(tmp, "shared")
    shared.write_text("😀 cat\n" + "line\n" * 20 + "end")
    with editor(shared) as tty:
        tty.send(b"\x13cat\n\x182")
        tty.expect(b"C-x o other pane")
        # Move only the top point, then edit before the bottom selection.
        tty.send(b"\x07\x01A\x18oB\x18o\x1f\x1b\x1f")
        tty.expect("A😀 B".encode())
        tty.send(prefix + b"g22\r\x05!\x18o?" + save + quit_keys)
    assert shared.read_text() == "A😀 B?\n" + "line\n" * 20 + "end!"

    # Repeating split mirrors the current file with other files open.
    with editor(a, b) as tty:
        tty.send(b"\x01\x03w2\x182\x05\x18oX\x18\x1b[C")
        tty.expect(b"Chez - 2/2")
        tty.send(b"\x18oY\x181" + save + quit_keys)
    assert a.read_bytes() == b"Xleft  rightY"
    a.write_bytes(b"left  right")

    open_key = b"\x18\x06"
    late = Path(tmp, "later 中.txt")
    late.write_bytes(b"\xff")
    with editor(a) as tty:
        tty.send(b"A" + open_key + b"\x07")
        tty.expect(b"Cancelled")
        tty.send(open_key + bytes(late) + b"\r")
        tty.expect(b"file is not UTF-8")
        late.write_bytes(b"right")
        tty.send(open_key + bytes(late) + b"\r")
        tty.expect(b"Chez - 2/2")
        tty.send(b"\x182" + open_key + os.fsencode(tmp) + b"/./a.txt\r")
        tty.expect(b"Chez * 1/2")
        tty.send(prefix + b"rright\rOK\ryes\r")
        tty.expect(b"2 matches")
        tty.send(b"\x1f\x1b\x1f" + save + b"\x18\x02")
        tty.expect(b"Buffers")
        tty.send(b"\x0eq")
        tty.expect(b"Previous buffer")
        tty.send(b"\x18\x02\x0e\r" + save + quit_keys)
    assert a.read_bytes() == b"Aleft  OK"
    assert late.read_bytes() == b"OK"

    state = Path(os.environ["CHEZ_EDITOR_STATE"])

    def drafts():
        return sorted(state.glob("*/*.draft"))

    def wait_for_drafts(contents):
        deadline = time.monotonic() + 3
        while True:
            try:
                if sorted(p.read_bytes() for p in drafts()) == sorted(contents):
                    return
            except FileNotFoundError:
                pass  # Save can unlink a draft between glob and read.
            if time.monotonic() > deadline:
                raise AssertionError(drafts())
            time.sleep(.03)

    def refused(marker, *args):
        r = subprocess.run([*command, *args], capture_output=True,
                           timeout=startup_timeout(command, startup_limit))
        assert r.returncode and marker in r.stderr, r.stderr

    # Names that look like paths still have independent scratch locks.
    # A crash must neither drop their text nor write it to those paths.
    named = Path(tmp, "new name.org")
    other = Path(tmp, "other name.txt")
    with editor(a, crash=True) as tty:
        tty.send(b"\x18b" + bytes(named) + b"\n")
        tty.expect(b"New buffer:")
        tty.send(b"one\x18b" + bytes(other) + b"\n")
        tty.expect(b"New buffer:")
        tty.send(b"two\x18b\r")
        wait_for_drafts([b"one", b"two"])
    assert not named.exists() and not other.exists()
    for destination, expected in ((named, b"one"), (other, b"two")):
        with editor("--recover") as tty:
            tty.send(save + bytes(destination) + b"\r")
            tty.expect(b"Saved")
            tty.send(quit_keys)
        assert destination.read_bytes() == expected
    assert not drafts()

    # Scratch is never backed by a similarly named file in the cwd.
    first = Path(tmp, "scratch.scm")
    second = Path(tmp, "scratch two.txt")
    third = Path(tmp, "copy.scm")
    old = a.read_bytes()
    with editor(crash=True) as tty:
        tty.send("中".encode())
        wait_for_drafts(["中".encode()])
    with editor() as blank:
        blank.expect(b"C-x C-f open")
        blank.send(quit_keys)
    with editor("--recover") as tty:
        tty.send(save + bytes(a) + b"\r")
        tty.expect(b"Destination exists")
        tty.send(save + bytes(first) + b"\r")
        tty.expect(b"Saved")
        tty.send(b"\x1f\x1b\x1f\x18Ntwo\x15\x18s")
        tty.expect(b"Save untitled buffers first")
        tty.send(save + bytes(second) + b"\r")
        tty.expect(b"Saved")
        tty.send(b"2\x18\x1b[C\x05!" + b"\x15\x18s")
        tty.expect(b"Saved 2 buffers")
        tty.send(b"\x18\x17" + bytes(third) + b"\r")
        tty.expect(b"Saved")
        tty.send(b"x" + save + quit_keys)
    assert a.read_bytes() == old
    assert first.read_text() == "中!" and second.read_text() == "two2"
    assert third.read_text() == "中!x" and not drafts()
    with editor(first, second) as tty:
        tty.send(b"1\x18\x1b[C3")
        second.write_text("changed")
        tty.send(b"\x15\x18s")
        tty.expect(b"No files saved")
        tty.send(quit_keys + b"yes\r")
    assert first.read_text() == "中!" and second.read_text() == "changed"

    table = Path(tmp, "palette.txt")
    table.write_text("alpha")
    with editor(table) as tty:
        tty.send(b"\x1bxunknown-name\r")
        tty.expect(b"No matching command")
        tty.send(b"\x1bx\r")
        tty.expect(b"Commands")
        tty.send(b"\x07\x1bx2 dupli\r")
        tty.expect(b"duplicate")
        tty.send(b"\x18h\x1bxupcase\r" + save)
        tty.expect(b"Saved")
        tty.send(quit_keys)
    assert table.read_text() == "ALPHA\nALPHA\nALPHA"
    with editor(table) as tty:
        tty.send(b"\x01\x00\x05\x1bxreplace\r\rresult\ryes\r")
        tty.expect(b"3 matches")
        tty.send(save + quit_keys)
    assert table.read_text() == "result\nresult\nresult"

    if embedded:
        config = Path(tmp, "settings", "revemacs")
        config.mkdir(parents=True)
        os.environ["XDG_CONFIG_HOME"] = str(config.parent)
        init = config / "init.scm"
        body = (scheme / "init.scm").read_text()
        legacy = init.with_suffix(".ss")
        legacy.write_text(body.replace("(define input-filter values)",
                                       "(define input-filter string-downcase)"))
        table.write_text("")
        with editor(table) as tty:
            tty.send(b"HELLO" + save + quit_keys)
        assert table.read_text() == "hello"
        table.write_text("")
        init.write_text(body + '\n(error \'profile "broken config")\n')
        for flags in ([], ["--scheme-init=" + str(init)]):
            result = subprocess.run([chez, "--batch", *flags], input=b"(quit)\n", capture_output=True)
            assert result.returncode and b"broken config" in result.stderr, result
        with editor(table, greeting=b"init.scm failed. Using defaults.") as tty:
            tty.send(b"a")
            tty.expect(b"Chez *")
            init.write_text(body.replace("(define input-filter values)",
                                         "(define input-filter string-upcase)"))
            tty.reload()
            tty.send(b"b" + save + quit_keys)
        assert table.read_text() == "aB"
        table.write_text("")
        init.write_text(body.replace("(define input-filter values)",
                                     "(define input-filter string-upcase)"))
        with editor(table) as tty:
            tty.send(b"a")
            tty.expect(b"Chez *")
            init.write_text(body + """
(file-hook! 'mode-activated (lambda (path why)
  (when (eq? why 'reload) (error 'profile "Mode activation failed"))))
""")
            tty.reload(b"Mode activation failed")
            tty.send(b"b" + save + quit_keys)
        assert table.read_text() == "AB"
        with editor("-Q", table) as tty:
            tty.send(b"\x05c" + save + quit_keys)
        assert table.read_text() == "ABc"
        init.write_text(body + """
(file-hook! 'mode-activated (lambda (path why)
  (when (and (eq? why 'save-as) (eq? 'scheme (mode-name (current-edit-mode))))
    (error 'profile "Mode rejected destination"))))
""")
        with editor("--scheme-init=" + str(init), table) as tty:
            target = Path(tmp, "denied.scm")
            tty.send(b"\x18\x17" + bytes(target) + b"\r")
            tty.expect(b"Mode rejected destination")
            tty.send(quit_keys)
        assert not target.exists()
        os.environ["XDG_CONFIG_HOME"] = "/nonexistent"

    scope = Path(tmp, "scope")
    scope.write_text("xx 😀xx xx")
    with editor(scope, crash=True) as tty:
        tty.send(b"\x13" + "😀xx".encode() + b"\n\x18nn")
        tty.expect(b"C-x n w to widen")
        tty.send(prefix + b"rxx\rZ\ryes\r")
        tty.expect(b"1 matches")
        wait_for_drafts(["xx 😀Z xx".encode()])
    with editor("--recover", scope) as tty:
        tty.send(b"\x1b<\x13" + "😀Z".encode() + b"\n\x18nn\x18h" + b"ok" + save)
        tty.expect(b"Saved")
        assert scope.read_text() == "xx ok xx"
        tty.send(b"\x18nw")
        tty.expect(b"xx ok xx")
        tty.send(quit_keys)

    close_key = b"\x18k"
    with editor(a, late) as tty:
        tty.send(b"\x03w2\x01A\x18o\x01B")
        wait_for_drafts([b"AAleft  OK", b"BOK"])
        tty.send(close_key + b"no\r" + close_key + b"yes\r")
        tty.expect(b"Buffer closed")
        wait_for_drafts([b"AAleft  OK"])
        with editor(late) as other:
            other.send(quit_keys)
        tty.send(b"\x1f" + open_key + bytes(late) + b"\r")
        tty.expect(b"Chez - 2/2")
        tty.send(close_key + close_key)
        tty.expect(b"*scratch*")
        tty.send(quit_keys)
    assert late.read_bytes() == b"OK" and not drafts()

    a.write_bytes(b"abc")
    b.write_bytes(b"abc")
    with editor(a, b, crash=True) as tty:
        refused(b"Already open", a)
        tty.send(prefix + b"ra\r" + "中".encode() + b"\ryes\r")
        tty.expect(b"2 matches")
        wait_for_drafts(["中bc".encode()] * 2)
    assert a.read_bytes() == b.read_bytes() == b"abc"
    assert all(p.stat().st_mode & 0o077 == 0 for p in drafts())
    refused(b"--recover", a)
    a.write_bytes(b"outside")
    refused(b"Disk version changed", "--recover", a)
    assert a.read_bytes() == b"outside" and len(drafts()) == 2
    a.write_bytes(b"abc")
    with editor("--recover", a, b) as tty:
        tty.send(save + b"\x18\x1b[C\x1f")
        tty.expect(b"Saved")
        wait_for_drafts([])
        tty.send(quit_keys)
    assert a.read_bytes() == "中bc".encode() and b.read_bytes() == b"abc"

    # A destination that passes the initial read but cannot be replaced
    # must not lose the subtree in the source, even across a crash.
    inbox, target = Path(tmp, "transfer.org"), Path(tmp, "destination.org")
    tree = "* TODO Move\n:PROPERTIES:\n:ID: a-1\n:END:\n** 中😀\n* Stay\n"
    dest = "* Unique Target\r\n"
    moved = dest + "** TODO Move\r\n:PROPERTIES:\r\n:ID: a-1\r\n:END:\r\n*** 中😀\r\n"
    inbox.write_bytes(tree.encode())
    target.write_bytes(dest.encode())
    save_all = b"\x15\x18s"
    with editor(inbox, target, crash=True) as tty:
        tty.send(b"\x15\x03\x17Unique Target\r")
        tty.expect(b"Refiled to")
        target.chmod(0o400)
        tty.send(save_all)
        tty.expect(b"Save All stopped. 0/2 saved.")
        assert inbox.read_bytes() == tree.encode() and target.read_bytes() == dest.encode()
        assert not list(Path(tmp).glob("*.chez-*"))
        assert sorted(p.read_bytes() for p in drafts()) == sorted([b"* Stay\n", moved.encode()])
    target.chmod(0o600)
    with editor("--recover", inbox, target) as tty:
        tty.send(save_all)
        tty.expect(b"Saved 2 buffers")
        tty.send(quit_keys)
    assert target.read_bytes() == moved.encode() and inbox.read_bytes() == b"* Stay\n"
    assert not drafts()
    print("Failed refile save, both drafts, restart, UTF-8 and CRLF recovery passed")

    with editor(b, crash=True) as tty:
        tty.send(b"\x18h\x7f")
        wait_for_drafts([b""])
    with editor("--recover", b) as tty:
        tty.send(save + quit_keys)
    assert b.read_bytes() == b"" and not drafts()

    missing = Path(tmp, "not-created")
    with editor(a, crash=True) as tty:
        tty.send(open_key + bytes(missing) + b"\rscratch")
        wait_for_drafts([b"scratch"])
    with editor("--recover", missing) as tty:
        tty.send(quit_keys + b"yes\r")
    assert not missing.exists() and not drafts()

    profile = Path(tmp, "profile.scm")
    source = (scheme / "init.scm").read_text()
    profile.write_text(source)
    os.environ["CHEZ_EDITOR_PROFILE"] = str(profile)
    with editor(missing) as tty:
        tty.send(b"a")
        tty.expect(b"Chez *")
        profile.write_text(source.replace("(define input-filter values)",
                                          "(define input-filter string-upcase)"))
        tty.reload()
        tty.send(b"b")
        tty.expect(b"aB")
        profile.write_text(source + '\n(error \'profile "late failure")\n')
        tty.reload(b"late failure")
        tty.send(b"c")
        tty.expect(b"aBC")
        tty.send(b"\x1f\x1f\x1b\x1f" + save + quit_keys)
    assert missing.read_bytes() == b"aB"
    profile.write_text(source.replace("(define input-filter values)",
                                      "(define input-filter string-upcase)"))
    with editor(missing, crash=True) as tty:
        tty.send(b"c")
        wait_for_drafts([b"aBC"])
    with editor("--recover", missing) as tty:
        tty.send(save + quit_keys)
    assert missing.read_bytes() == b"aBC"
    # Keep point at a scalar offset only for the corresponding disk version.
    place = Path(tmp, "place.txt")
    place.write_text("😀中文")
    profile.write_text(source)
    with editor(place) as tty:
        tty.send(b"\x06\x06" + quit_keys)
    with editor(a) as tty:
        tty.send(open_key + bytes(place) + b"\rX" + save + quit_keys)
    assert place.read_text() == "😀中X文"
    place.write_text("outside")
    with editor(place) as tty:
        tty.send(b"Y" + save + quit_keys)
    assert place.read_text() == "Youtside"
    profile.write_text(source + "\n(remember-positions! #f)\n")
    with editor(place) as tty:
        tty.send(b"Z" + save + quit_keys)
    assert place.read_text() == "ZYoutside"

    # Reject visits before publishing, keep old hooks on failed reload,
    # and do not turn an after-save notification failure into a dirty edit.
    profile.write_text(source + """
(file-hook! 'visit (lambda (path text)
  (when (equal? text "abc") (error 'visit "blocked visit"))))
(file-hook! 'before-save (lambda (path text) (error 'check "save blocked")))
""")
    b.write_bytes(b"abc")
    with editor(place) as tty:
        tty.send(open_key + bytes(b) + b"\r")
        tty.expect(b"blocked visit")
        profile.write_text(source + "\n(file-hook! 'after-save (lambda () #t))\n")
        tty.reload(b"two-argument handler")
        tty.send(b"\x01Q" + save)
        tty.expect(b"save blocked")
        assert place.read_text() == "ZYoutside"
        profile.write_text(source + """
(file-hook! 'after-save (lambda (path text) (error 'log "notification failed")))
(file-hook! 'before-close (lambda (path dirty?) (error 'close "keep open")))
""")
        tty.reload()
        tty.send(save)
        tty.expect(b"File saved. An after-save hook failed")
        assert place.read_text() == "QZYoutside"
        tty.send(open_key + bytes(b) + b"\r")
        tty.expect(b"Chez - 2/2")
        tty.send(close_key)
        tty.expect(b"keep open")
        tty.send(b"\x01B\x18\x1b[C\x01A\x15\x18s")
        tty.expect(b"Saved 2 buffers. File saved. An after-save hook failed")
        assert place.read_text() == "AQZYoutside" and b.read_text() == "Babc"
        profile.write_text(source)
        tty.reload()
        tty.send(b"\x15\x18s")
        tty.expect(b"Saved 0 buffers")
        assert b.read_text() == "Babc"
        tty.send(close_key + quit_keys)
    assert not drafts()
    code = Path(tmp, "edit.scm")
    code.write_text("(outer (inner 1))")
    with editor(code) as tty:
        tty.send(b"\x13inner\r" + prefix + b"e\x18nn")
        tty.expect(b"C-x n w to widen")
        # Narrowing preserves the region. Clear it before editing the line
        # so undo restores a caret and the later RET inserts at that point.
        tty.send(b"\x07\x01" + prefix + b"/" + save)
        tty.expect(b"Saved")
        assert code.read_text() == "(outer ;; (inner 1))"
        tty.send(b"\x1f\x18nw\x05\r(\r\tcode" + save + quit_keys)
    assert code.read_text() == "(outer (inner 1))\n(\n code\n )"

    # Fail *after* the grouped command has staged both documents.
    # Redo must still be available and no staged region can escape.
    u, v = Path(tmp, "hooks.py"), Path(tmp, "hooks.c")
    u.write_text("a")
    v.write_text("a")
    profile.write_text(source + """
(command-hook! 'before-command
  (lambda (name path point)
    (when (equal? name "duplicate") (error 'test "duplicate disabled"))))
(command-hook! 'after-command
  (lambda (name path point)
    (when (and (eq? 'python (mode-name (current-edit-mode))) (equal? name "replace"))
      (error 'test "reject grouped edit"))))
""")
    with editor(u, v) as tty:
        tty.send(prefix + b"d")
        tty.expect(b"duplicate disabled")
        tty.send(b"b\x1f" + prefix + b"r" + b"a\rX\ryes\r")
        tty.expect(b"reject grouped edit")
        tty.send(b"\x1b\x1f" + prefix + b"/" + save + b"\x18\x1b[C" + prefix + b"/" + save)
        tty.expect(b"Saved")
        tty.expect(b"Saved")
        profile.write_text(source + """
(editor-mode! 'custom '(".c") "!!" 3)
""")
        tty.reload()
        tty.send(b"\x01" + prefix + b"/\x05\r\t" + save + quit_keys)
    assert u.read_text() == "# ba"
    assert v.read_text() == "!! // a\n   "
    del os.environ["CHEZ_EDITOR_PROFILE"]

    # Edit a real copy of a library that drives this editor, and load
    # the resulting file in a fresh Chez process using only the fixture.
    lib = Path(tmp, "cf")
    lib.mkdir()
    for dep in ("scope.scm", "budget.scm", "timing.scm", "programs.scm"):
        (lib / dep).write_bytes((scheme / "cf" / dep).read_bytes())
    module = lib / "hooks.scm"
    original = (scheme / "cf" / module.name).read_bytes()
    form = b"(registry-places? live)"
    assert original.count(form) == 1
    module.write_bytes(original)
    with editor(module) as tty:
        tty.send(b"\x13registry-places? live\r" + prefix + b"e\x18nn")
        tty.expect(b"C-x n w to widen")
        tty.send(b"\x18h" + prefix + b"w\x07\x01\x06not ")
        # Point now precedes the inner expression. Its delimiters
        # have the matching face while the keyword keeps its color.
        match = b"\x1b[1m\x1b[48;5;24m"
        tty.expect(b"(\x1b[38;5;161mnot\x1b[0m " + match + b"(\x1b[0mregistry-places? live"
                   + match + b")\x1b[0m)")
        tty.send(b"\x1f\x1b\x1f" + save)
        tty.expect(b"Saved")
        tty.send(b"\x18nw" + quit_keys)
    assert module.read_bytes() == original.replace(form, b"(not " + form + b")")
    check = Path(tmp, "check.scm")
    check.write_text("(import (chezscheme))\n"
                     "(library-extensions (cons '(\".scm\" . \".fasl\") (library-extensions)))\n"
                     "(import (cf hooks))\n"
                     "(unless (eq? #t (remember-positions?)) (exit 1))\n")
    subprocess.run([chez, *([] if embedded else ["--libdirs", tmp]), "--script", check],
                   cwd=tmp, check=True, timeout=4)

    project = Path(tmp, "project")
    sub = project / "library"
    sub.mkdir(parents=True)
    (project / ".chez-project").touch()
    caller = project / "main.scm"
    caller.write_text("(square 5)\n")
    target = sub / "math.scm"
    target.write_text("; 😀\n(define (square n) (* n n))\n")
    broken = sub / "broken.scm"
    broken.write_text("(test ]\n")
    (project / "binary.scm").write_bytes(b"(define square 0)\x00")
    (project / "large.scm").write_bytes(b"(define square 0)" + b" " * 2097152)
    (project / "cycle").symlink_to(project)
    (project / "build").mkdir()
    (project / "build" / "generated.scm").write_text("(define square 1)")
    proj = b"\x18p"
    with editor(caller) as tty:
        tty.send(b"\x06\x1b.")
        tty.expect(b"definition  1")
        tty.send(b"cube\x1b,")
        tty.expect(b"Previous location")
        tty.send(b"\x13square\ncube\x1b.")
        tty.expect(b"definition  1")
        tty.send(save + b"\x1b," + save)
        tty.expect(b"Saved")
        tty.expect(b"Previous location")
        tty.expect(b"Saved")
        tty.send(b"\x1b?")
        tty.expect(b"references  2")
        tty.send(b"\x07" + proj + b"l")
        tty.expect(b"Unexpected closing delimiter")
        tty.send(b"\x04)" + save + proj + b"l")
        tty.expect(b"diagnostics  0")
        tty.send(proj + b"fmain.scm\r")
        tty.expect(b"Opened main.scm")
        tty.send(b"\x1bsr* n n\r")
        tty.expect(b"search  1")
        tty.send(b"+ n n" + save + quit_keys)
    assert caller.read_text() == "(cube 5)\n"
    assert target.read_text() == "; 😀\n(define (cube n) (+ n n))\n"
    assert broken.read_text() == "(test )\n"

    # Re-index equal-length edits even if the writer preserves the mtime.
    with editor(caller) as tty:
        tty.send(proj + b"l")
        tty.expect(b"diagnostics  0")
        stamp = broken.stat()
        broken.write_text("(test ]\n")
        os.utime(broken, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
        tty.send(proj + b"l")
        tty.expect(b"Unexpected closing delimiter")
        tty.send(quit_keys)
    broken.write_text("(test )\n")

    # A result selected from an older disk scan must never replace a
    # different range after the file changes while the picker is open.
    with editor(caller) as tty:
        tty.send(b"\x1bsrcube\r")
        tty.expect(b"search  2")
        target.write_text("external change")
        tty.send(b"\x0e\r")
        tty.expect(b"Result changed on disk")
        tty.send(quit_keys)
    assert target.read_text() == "external change"

    if sys.argv[1] != "--package":
        os.environ["EMACS_CHEZ"] = str(chez)
    root = Path(tmp, "job 'space $foo")
    (root / "src").mkdir(parents=True)
    (root / ".chez-project").touch()
    main = root / "src/main.scm"
    main.write_text("main")
    lib = root / "lib.scm"
    lib.write_text("first\n中ab\n")
    (root / "Makefile").write_text("test:\n\t@echo tested\n")
    with editor(main) as tty:
        tty.send(proj + b"csleep 0.3; echo lib.scm:2:2: problem >&2; exit 9\r")
        tty.expect(b"compile running on disk")
        tty.send(b"hello" + save)
        tty.expect(b"Saved")
        tty.expect(b"compile exited 9")
        tty.send(b"\x18\x60")
        tty.expect(b"lib.scm:2:2: problem")
        tty.send(b"!" + save + b"\x1b,")
        tty.expect(b"Previous location")
        tty.send(proj + b"t")
        tty.expect(b"[make test]")
        tty.send(b"\r")
        tty.expect(b"test exited 0")
        tty.send(proj + b"O")
        tty.expect(b"tested")
        tty.send(b"\x07" + proj + b"csleep 15\r")
        tty.expect(b"compile running on disk")
        tty.send(proj + b"t")
        tty.expect(b"[make test]")
        tty.send(b"echo test-alive; sleep 15\r")
        tty.expect(b"test running on disk")
        tty.send(proj + b"K")
        tty.expect(b"Stop job")
        tty.send(b"compile\r")
        tty.expect(b"Job stopped")
        # Output is a snapshot. The other shell may still be starting
        # when cancellation returns, so reopen only while its log is empty.
        deadline = time.monotonic() + 3
        while True:
            tty.send(proj + b"O")
            try:
                tty.expect(b"test-alive", .1)
                break
            except AssertionError:
                if time.monotonic() >= deadline or b"test running on disk" not in tty.pending:
                    raise
                tty.expect(b"test running on disk")
        tty.send(b"\x07" + proj + b"K")
        tty.expect(b"Job stopped")
        tty.send(proj + b"chead -c 300000 /dev/zero; echo; echo tail-message\r")
        tty.expect(b"compile exited 0 (truncated)")
        tty.send(proj + b"O")
        tty.expect(b"tail-message")
        tty.send(b"\x07")
        tty.send(proj + b"cecho lib.scm:2:2: problem\r")
        tty.expect(b"compile running on disk")
        tty.expect(b"compile exited 0")
        assert lib.read_text() == "first\n中!ab\n"
        # Simulate filesystems where this quick rewrite gets the same
        # timestamp. The visited source still has a saved revision.
        previous_stat = lib.stat()
        lib.write_text("changed")
        os.utime(lib, ns=(previous_stat.st_atime_ns, previous_stat.st_mtime_ns))
        tty.send(proj + b"n")
        tty.expect(b"Source changed after launch")
        tty.send(quit_keys)
    assert main.read_text() == "hellomain"

    # Complete from the project and the Chez environment without evaluating
    # a library, then choose and cancel ambiguous names.
    completions = root / "src" / "completion.scm"
    names = root / "names.scm"
    names.write_text('(error "do not evaluate")\n(define (my-独特 x) x)\n'
                     '(define (my-独特 y) y)\n(define my-other 1)\n')
    completions.write_text("(my-独")
    with editor(completions) as tty:
        tty.send(b"\x05\x1b/")
        tty.expect("(my-独特".encode())
        tty.send(b"\x1f")
        tty.expect(b"Chez -")
        tty.send(b"\x1b\x1f string-lengt\x1b\t")
        tty.expect(b"string-length")
        tty.send(b" my-\x1b/")
        tty.expect(b"complete  2")
        tty.send(b"\x07\x1b/")
        tty.expect(b"complete  2")
        tty.send(b"\r" + save + quit_keys)
    assert completions.read_text() == "(my-独特 string-length my-other"

    # The editor must invoke the same interpreter even from a path containing
    # quotes and spaces. Exercise an actual Chez reader error, fix and rerun.
    script = root / "src" / "it's my script.scm"
    script.write_text('(display "good")\n(newline]\n')
    with editor(script) as tty:
        tty.send(proj + b"e")
        tty.expect(b"Type yes")
        original = script.read_bytes()
        script.write_text('(display "external")')
        tty.send(b"yes\r")
        tty.expect(b"Save or reconcile")
        script.write_bytes(original)
        tty.send(proj + b"eyes\r")
        tty.expect(b"script exited ")
        tty.send(proj + b"n")
        tty.expect(b"at line 2, char ")
        tty.send(b"\x02\x04)" + proj + b"e")
        tty.expect(b"Save or reconcile")
        tty.send(save + proj + b"eyes\r")
        tty.expect(b"script exited 0")
        tty.send(proj + b"O")
        tty.expect(b"good")
        tty.send(b"\x07" + quit_keys)
    assert script.read_text() == '(display "good")\n(newline)\n'

    with editor(main) as tty:
        tty.send(proj + b"c" + b" " * 120 + b"echo active-output; sleep 30")
        tty.expect(b"active-output; sleep 30")
        tty.send(b"\r")
        tty.expect(b"compile running on disk")
        time.sleep(.1)
        tty.send(proj + b"O")
        tty.expect(b"active-output")
        tty.send(b"\x07" + quit_keys)

    if sys.platform == "darwin" and Path("/usr/bin/cc").exists():
        p = Path(tmp, "one.c")
        p.write_text("int main() {\n  return bad;\n}\n")
        with editor(p) as tty:
            tty.send(b"\x18pccc -fsyntax-only one.c\r")
            tty.expect(b"compile exited 1")
            tty.send(b"\x18pn")
            tty.expect(b"one.c:2:10:")
            tty.send(b"\x04\x04\x040" + save)
            tty.expect(b"Saved")
            tty.send(b"\x18pc\r")
            tty.expect(b"compile exited 0")
            tty.send(quit_keys)
        assert p.read_text() == "int main() {\n  return 0;\n}\n"
        print('Clang error, fix, rebuild passed')

    os.environ["SHELL"] = "/bin/sh"
    terminal_root = Path(tmp, "shell space")
    (terminal_root / "sub").mkdir(parents=True)
    (terminal_root / ".chez-project").touch()
    doc = terminal_root / "sub" / "test.txt"
    doc.write_text("left")
    with editor(doc) as tty:
        tty.send(b"\x05A\x18ps")
        tty.expect(b"Terminal   C-] editor")
        tty.send(b"echo $$ > session; printf 'PTY-%s' working; echo\r")
        tty.expect(b"PTY-working")
        tty.send(b"stty size\r")
        tty.expect(b"11 89")
        # Eleven visible rows with one row of overlap per page. Ensure
        # paging redraws without waiting for the child to emit more bytes.
        tty.send(b"i=0; while [ $i -lt 26 ]; do i=$((i+1)); echo scroll-$i; done\r")
        tty.expect(b"scroll-26")
        tty.send(b"\x1b[5;2~")
        prior = tty.expect(b"History 10/")
        assert b"scroll-12" in prior and b"scroll-26" not in prior
        tty.send(b"\x1b[6;2~")
        tty.expect(b"scroll-26")
        tty.expect(b"Terminal   C-] editor")
        tty.send(b"\x1b[5;2~")
        tty.expect(b"History 10/")
        tty.send(b"printf 'resume-%s\\n' live\r")
        tty.expect(b"resume-live")
        # Bracketed paste belongs to the foreground program, including
        # control keys and a terminator split across reads.
        raw = b"\x1b[200~\x1d\x1b[5;2~\x1b[6;2~\x1b[201~"
        tty.send(b"stty raw -echo; printf '\\033[?2004hraw-%s' ready; "
                 + f"dd bs=1 count={len(raw)} of=pasted 2>/dev/null; ".encode()
                 + b"stty sane; printf '\\033[?2004lpaste-%s\\n' done\r")
        tty.expect(b"raw-ready")
        tty.send(raw[:-3])
        time.sleep(.05)
        tty.send(raw[-3:])
        tty.expect(b"paste-done")
        assert (terminal_root / "pasted").read_bytes() == raw
        tty.send(b"\x1d")
        tty.expect(b"Terminal hidden")
        tty.send(b"B" + save + b"\x03W/terminal\r")
        tty.expect(b"Saved")
        tty.expect(b"Terminal   C-] editor")
        tty.resize(22, 100)
        time.sleep(.12)
        tty.send(b"stty size\r")
        tty.expect(b"21 99")
        tty.send(b'test "$$" = "$(cat session)" && printf "same-%s\\n" shell\r')
        tty.expect(b"same-shell")
        tty.send(b"sleep 30\r")
        time.sleep(.1)
        tty.send(b"\x03")
        time.sleep(.05)
        tty.send(b"printf 'ctrl-%s\\n' works\r")
        tty.expect(b"ctrl-works")
        tty.send(b"exit\r")
        tty.expect(b"Shell exited")
        tty.send(quit_keys)
    assert doc.read_text() == "leftAB"
    assert (terminal_root / "session").read_text().strip().isdigit()

    # Keep one process alive across the whole edit/run cycle. A profile
    # reload must preserve the cross-buffer undo group as well as focus.
    work = Path(tmp, "daily session")
    work.mkdir()
    (work / ".chez-project").touch()
    entry, ops = work / "entry.scm", work / "ops.scm"
    entry.write_text('(load "ops.scm")\n(printf "answer=~a" (calc-sq')
    ops.write_text('(define (calc-square x) (* x x))\n')
    with editor(entry) as tty:
        tty.send(b"\x0e\x05\x1b/")
        tty.expect(b"calc-square")
        tty.send(b" 7))\x01\x13calc-square\n\x1b.")
        tty.expect(b"definition  1")
        tty.send(b"\x1b,")
        tty.expect(b"Previous location")
        tty.send(b"\x1bxreplace\r\rsquared\ryes\r")
        tty.expect(b"2 matches")
        tty.reload()
        tty.send(b"\x18u\x15\x18s")
        tty.expect(b"Saved 1 buffer")
        assert entry.read_text().endswith("(calc-square 7))")
        assert ops.read_text() == "(define (calc-square x) (* x x))\n"
        tty.send(b"\x1b\x1f\x15\x18s")
        tty.expect(b"Saved 2 buffers")
        tty.send(proj + b"eyes\r")
        tty.expect(b"script exited 0")
        tty.send(proj + b"O")
        tty.expect(b"answer=49")
        tty.send(b"\x07" + proj + b"s")
        tty.expect(b"Terminal   C-] editor")
        tty.send(b"grep -q squared ops.scm && printf 'both-%s\\n' saved\r")
        tty.expect(b"both-saved")
        tty.send(b"\x1d")
        tty.expect(b"Terminal hidden")
        tty.send(quit_keys)
    assert entry.read_bytes() == b'(load "ops.scm")\n(printf "answer=~a" (squared 7))'
    assert ops.read_bytes() == b"(define (squared x) (* x x))\n"
    assert not drafts()
    print("Single-session Scheme edit, reload, undo, save, run and shell passed")

    if os.environ.get("EMACS_CHEZ_TTY_BENCH"):
        paths = Path(tmp, "paths")
        paths.mkdir()
        (paths / ".chez-project").touch()
        for k in range(16):
            folder = paths / f"group-{k}"
            folder.mkdir()
            for j in range(256):
                (folder / f"catalog-{k * 256 + j:04}.scm").touch()
        with editor(paths / "group-0" / "catalog-0000.scm") as tty:
            tty.expect(b"\x1b[?25h")
            start = time.perf_counter_ns()
            tty.send(b"\x03f")
            tty.expect(b"Files 1/4097")
            tty.expect(b"\x1b[?25h")
            initial = (time.perf_counter_ns() - start) / 1e6
            times = []
            for i in range(21):
                start = time.perf_counter_ns()
                tty.send(b"ctlgscm 3709 !old")
                tty.expect(b"Files 1/1  Filter: ctlgscm 3709 !old")
                tty.expect(b"\x1b[?25h")
                times.append((time.perf_counter_ns() - start) / 1e6)
                tty.send(b"\x15")
                tty.expect(b"Files 1/4097")
                tty.expect(b"\x1b[?25h")
            warm = sorted(times[1:])
            print(f"Workbench 4096 files, first {initial:.2f} ms,"
                  f" 3 terms n=20 p50 {warm[9]:.2f} ms, p95 {warm[18]:.2f} ms")
            tty.send(b"\x07" + quit_keys)
        lookup = Path(tmp, "filter.txt")
        lookup.write_text("".join(f"文档 alpha x{i % 10} beta gamma old\n" for i in range(20000)))
        with editor(lookup) as tty:
            tty.expect(b"\x1b[?25h")
            start = time.perf_counter_ns()
            tty.send(b"\x1bsl")
            tty.expect(b"Lines 1/20000")
            tty.expect(b"\x1b[?25h")
            initial = (time.perf_counter_ns() - start) / 1e6
            times = []
            for i in range(21):
                start = time.perf_counter_ns()
                tty.send("BETA x1 !bad 文档".encode())
                tty.expect("Lines 1/2000 (first 200)  Filter: BETA x1 !bad 文档".encode())
                tty.expect(b"\x1b[?25h")
                times.append((time.perf_counter_ns() - start) / 1e6)
                tty.send(b"\x15")
                tty.expect(b"Lines 1/20000")
                tty.expect(b"\x1b[?25h")
            warm = sorted(times[1:])
            print(f"Consult 20000 lines, first {initial:.2f} ms,"
                  f" 4 terms n=20 p50 {warm[9]:.2f} ms, p95 {warm[18]:.2f} ms")
            tty.send(b"\x07" + quit_keys)
        corpus = Path(tmp, "corpus")
        corpus.mkdir()
        sample = "(define (square x) (* x x))\n" * 256
        for i in range(128):
            (corpus / f"{i}.scm").write_text(f";{i:03d}\n" + sample)
        with editor(corpus / "0.scm") as tty:
            tty.expect(b"\x1b[?25h")
            timings = {b"diagnostics  0": [], b"search  0": []}
            for _ in range(21):
                for keys, marker in ((proj + b"l", b"diagnostics  0"),
                                     (b"\x1bsrabsent\r", b"search  0")):
                    start = time.perf_counter_ns()
                    tty.send(keys)
                    tty.expect(marker)
                    tty.expect(b"\x1b[?25h")
                    timings[marker].append((time.perf_counter_ns() - start) / 1e6)
            for marker, samples in timings.items():
                warm = sorted(samples[1:])
                print(f"Project {marker!r}, 128 files, {128 * (5 + len(sample))} bytes,"
                      f" first {samples[0]:.2f} ms, n=20 p50 {warm[9]:.2f} ms,"
                      f" p95 {warm[18]:.2f} ms")
            tty.send(quit_keys)
        for layout in ("24 buffers", "3 panes", "syntax"):
            styled = roots[0] / "bench.scm"
            styled.write_text("(define (f x) (+ x 1))\n" * 1536)
            docs = many if layout == "24 buffers" else [styled]
            with editor(*docs) as tty:
                tty.expect(b"\x1b[?25h")
                if layout == "3 panes":
                    for split in (b"\x183", b"\x03ws"):
                        tty.send(b"\x07" + split)
                        tty.expect(b"C-x o other pane")
                        tty.expect(b"\x1b[?25h")
                samples = []
                for i in range(110):
                    start = time.perf_counter_ns()
                    tty.send(b"a")
                    tty.expect(b"\x1b[?25h")
                    if i >= 10:
                        samples.append((time.perf_counter_ns() - start) / 1e6)
                samples.sort()
                print(f"TTY {layout}, n=100, p50 {samples[49]:.3f} ms,"
                      f" p95 {samples[94]:.3f} ms")
                tty.send(quit_keys + b"yes\r")
        for length, layout in ((16, "single"), (1000000, "single"),
                               (1000000, "split"), (1000000, "narrow"),
                               (1000000, "job")):
            a.write_bytes(b"x" * length)
            with editor(a) as tty:
                tty.expect(b"\x1b[?25h")
                if layout == "job":
                    tty.send(proj + b"csleep 30\r")
                    tty.expect(b"compile running on disk")
                    tty.expect(b"\x1b[?25h")
                if layout == "narrow":
                    tty.send(b"\x05\x00" + b"\x02" * 32 + b"\x18nn")
                    tty.expect(b"C-x n w to widen")
                    tty.expect(b"\x1b[?25h")
                if layout == "split":
                    tty.send(b"\x182")
                    tty.expect(b"C-x o other pane")
                    tty.expect(b"\x1b[?25h")
                tty.send(b"\x05")
                tty.expect(b"\x1b[?25h")
                samples = []
                for i in range(110):
                    start = time.perf_counter_ns()
                    tty.send(b"a")
                    tty.expect(b"\x1b[?25h")
                    if i >= 10:
                        samples.append((time.perf_counter_ns() - start) / 1e6)
                samples.sort()
                print(f"TTY {length} chars, layout={layout}, n=100, p50 {samples[49]:.3f} ms,"
                      f" p95 {samples[94]:.3f} ms")
                tty.send(quit_keys + b"yes\r")
