# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise the installed GTK event path on an isolated Xvfb display."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
from editor_pty import editor, exe

xdotool = sys.argv[4]
scenario = sys.argv[5] if len(sys.argv) > 5 else "all"
if scenario not in ("all", "gtk-gui-startup", "gtk-gui", "gtk-gui-workbench",
                    "gtk-gui-project", "gtk-gui-picker"):
    raise ValueError(f"Unknown GTK scenario {scenario}")


def xdo(*args, check=True):
    return subprocess.run([xdotool, *map(str, args)], check=check, timeout=5,
                          capture_output=True, text=True).stdout.strip()


def wait(predicate, reason):
    deadline = time.monotonic() + 8
    while time.monotonic() < deadline:
        result = predicate()
        if result:
            return result
        if child.poll() is not None:
            raise AssertionError(f"Editor exited with {child.returncode} while waiting for {reason}")
        time.sleep(.03)
    titles = [xdo("getwindowname", i, check=False) for i in window(".")]
    sample = path.read_bytes()[:256] if path.is_file() else None
    raise AssertionError(f"Timed out waiting for {reason}. Windows {titles!r}, file {sample!r}")


def window(name):
    return xdo("search", "--all", "--onlyvisible", "--pid", child.pid, "--name", name,
               check=False).splitlines()


def keys(*chords):
    xdo("key", "--delay", 18, *chords)


def click(x, y=40):
    xdo("mousemove", "--window", main, x, y, "click", "1")


def drag_border(x, y, dx, dy):
    xdo("mousemove", "--window", main, x, y, "mousedown", 1)
    for i in range(1, 5):
        xdo("mousemove", "--window", main, x + dx * i, y + dy * i, "sleep", ".04")
    xdo("mouseup", 1)


def contents(expected):
    wait(lambda: path.is_file() and path.read_bytes() == expected.encode(), repr(expected))


def pick(title, query):
    picker = wait(lambda: window(title), title)[0]
    xdo("windowfocus", "--sync", picker)
    xdo("type", "--delay", 20, query)
    keys("Return")
    wait(lambda: not window(title), "accept " + title)


with tempfile.TemporaryDirectory(prefix="Rev GTK ") as directory:
    home = Path(directory)
    env = dict(os.environ, HOME=directory, SHELL="/bin/sh", CHEZ_EDITOR_STATE=str(home / "state"),
               GDK_BACKEND="x11", GSETTINGS_BACKEND="memory", GTK_IM_MODULE="simple",
               GDK_SCALE="1", GDK_DPI_SCALE="1", GTK_THEME="Adwaita",
               XDG_CONFIG_HOME=str(home / "config"), LC_ALL="C.UTF-8", G_DEBUG="fatal-criticals")
    env.pop("CHEZ_EDITOR_PROFILE", None)
    if scenario in ("all", "gtk-gui-picker"):
        path = home / "unused"
        script = Path(__file__).resolve().with_name("desktop-picker.scm")
        child = subprocess.Popen([exe, "--script", script, sys.argv[3], "--check"], cwd=home, env=env)
        try:
            for step, arrow in (("tail", "Up"), ("replace", "Down"), ("shorten", "Down"),
                                ("empty", None), ("reopen", "Up")):
                dialog = wait(lambda: window(f"^Picker {step}$"), step)[0]
                xdo("windowfocus", "--sync", dialog)
                if arrow:
                    keys(arrow, "Return")
                else:
                    keys("Escape")
            assert child.wait(timeout=6) == 0
        finally:
            if child.poll() is None:
                child.kill()
                child.wait()

    if scenario in ("all", "gtk-gui-startup"):
        # The exact same executable must honor -nw with a working display.
        path = home / "terminal.txt"
        with editor(path, "live display", DISPLAY=os.environ["DISPLAY"],
                    XAUTHORITY=os.environ.get("XAUTHORITY", ""), GDK_BACKEND="x11",
                    LC_ALL="C.UTF-8") as (send, check):
            check(b"!", "!live display")

        child = subprocess.Popen([exe], cwd=home, env=env)
        try:
            main = wait(lambda: window("scratch.*Rev Emacs"), "the initial scratch buffer")[0]
            xdo("windowfocus", "--sync", main)
            click(500, 386)
            dialog = wait(lambda: window("^M-x$"), "commands from the welcome screen")[0]
            xdo("windowfocus", "--sync", dialog)
            keys("Escape")
            wait(lambda: not window("^M-x$"), "cancel commands")
            xdo("windowfocus", "--sync", main)
            keys("a")
            wait(lambda: "*scratch* *" in xdo("getwindowname", main), "type directly into scratch")
            click(500, 386)
            keys("ctrl+z")
            wait(lambda: "*scratch* —" in xdo("getwindowname", main), "undo the only edit")
            keys("ctrl+x", "ctrl+c")
            assert child.wait(timeout=6) == 0
        finally:
            if child.poll() is None:
                child.kill()
                child.wait()

    if scenario in ("all", "gtk-gui-project"):
        project = home / "picker"
        (project / ".git").mkdir(parents=True)
        (project / ".git" / "HEAD").write_text("ref: refs/heads/main\n")
        path = project / "start.txt"
        path.write_text("untouched")
        (project / "a.txt").write_text("first")
        target = project / "picked.cpp"
        target.write_text("selected")
        git = project / "git"
        git.write_text('#!/bin/sh\ncd "$(dirname "$0")" || exit 1\ntouch started\n'
                       "while [ ! -f release ]; do sleep .03; done\n"
                       "printf 'a.txt\\0picked.cpp\\0'\n")
        git.chmod(0o755)
        child = subprocess.Popen([exe, "-Q", "--", path], cwd=project,
                                 env=dict(env, PATH=str(project) + ":" + env["PATH"]))
        try:
            main = wait(lambda: window("start.txt"), "the project window")[0]

            def start_scan():
                xdo("windowfocus", "--sync", main)
                keys("ctrl+x", "p", "f")
                dialog = wait(lambda: window("Reading project files"), "the scan")[0]
                xdo("windowfocus", "--sync", dialog)
                wait(lambda: (project / "started").is_file(), "the Git process")

            start_scan()
            keys("Down", "ctrl+g")
            wait(lambda: not window("Reading project files"), "cancel the scan")
            assert not window("^Files"), "Cancellation started a fallback listing"
            (project / "started").unlink()
            start_scan()
            xdo("type", "--delay", 12, "picked")
            keys("Return")
            (project / "release").touch()
            wait(lambda: target.name in xdo("getwindowname", main), "the pending query")
            assert path.read_text() == "untouched"
            xdo("windowfocus", "--sync", main)
            keys("ctrl+x", "ctrl+c")
            assert child.wait(timeout=6) == 0
        finally:
            if child.poll() is None:
                child.kill()
                child.wait()

    server = f"rev-gtk-{os.getpid()}"
    for mode in ([], ["--gui", "--server=" + server]):
        if scenario not in ("all", "gtk-gui-workbench" if mode else "gtk-gui"):
            continue
        if mode:
            path = home / "折叠.org"
            path.write_bytes("* First\nbody\n** Child\ntext\n* Next\n".encode())
        else:
            path = home / "窗口编辑 😀.txt"
            path.write_bytes("中文😀initial\r\n".encode())
        child = subprocess.Popen([exe, *mode, "-Q", "--", path], cwd=home, env=env)
        try:
            main = wait(lambda: window("Rev Emacs"), "the editor window")[0]
            wait(lambda: path.name in xdo("getwindowname", main), "the Unicode file name")
            xdo("windowfocus", "--sync", main)
            if not mode:
                keys("Right", "Right", "Right", "Left", "exclam", "ctrl+s")
                contents("中文!😀initial\r\n")
                keys("ctrl+z", "ctrl+s")
                contents("中文😀initial\r\n")
                keys("ctrl+shift+z", "ctrl+s")
                contents("中文!😀initial\r\n")
                keys("alt+x")
                pick("^M-x$", "buffer end-of")
                xdo("windowfocus", "--sync", main)
                keys("Z", "ctrl+x", "ctrl+s")
                contents("中文!😀initial\r\nZ")
                keys("ctrl+u", "3", "a", "ctrl+s")
                contents("中文!😀initial\r\nZaaa")
                keys("ctrl+u", "ctrl+g", "b", "ctrl+u", "0", "q", "ctrl+s")
                contents("中文!😀initial\r\nZaaab")
                keys("alt+minus", "2", "ctrl+f", "exclam", "ctrl+s")
                contents("中文!😀initial\r\nZaa!ab")
                keys("ctrl+u", "2", "ctrl+x", "u", "ctrl+s")
                contents("中文!😀initial\r\nZaaa")
                keys("ctrl+z", "ctrl+End", "ctrl+s")
                contents("中文!😀initial\r\nZ")
                keys("F3", "q", "F4", "ctrl+s")
                contents("中文!😀initial\r\nZqq")
                keys("BackSpace", "BackSpace", "ctrl+s")
                contents("中文!😀initial\r\nZ")
                # GTK collects a complete query at once. Replay its answer
                # through the common macro stream, without a second dialog.
                keys("ctrl+Home", "F3", "alt+x")
                pick("^M-x$", "isearch-forward")
                pick("^I-search", "i")
                xdo("windowfocus", "--sync", main)
                keys("exclam", "F4", "ctrl+s")
                contents("中文!😀i!ni!tial\r\nZ")
                keys("ctrl+z", "ctrl+z", "ctrl+End", "ctrl+s")
                contents("中文!😀initial\r\nZ")
                keys("alt+b", "question", "ctrl+s")
                contents("中文!😀initial\r\n?Z")
                keys("ctrl+z", "ctrl+Home", "alt+shift+period", "alt+b", "alt+f", "exclam", "ctrl+s")
                contents("中文!😀initial\r\nZ!")
                keys("ctrl+z", "ctrl+s")
                contents("中文!😀initial\r\nZ")
                keys("alt+shift+semicolon")
                dialog = wait(lambda: window("^Eval Scheme"), "the Meta-colon prompt")[0]
                xdo("windowfocus", "--sync", dialog)
                keys("Escape")
                wait(lambda: not window("^Eval Scheme"), "cancel Meta-colon")
                xdo("windowfocus", "--sync", main)
                keys("ctrl+shift+n")
                wait(lambda: "*scratch*" in xdo("getwindowname", main), "a new buffer")
                keys("ctrl+Tab")
                wait(lambda: path.name in xdo("getwindowname", main), "the saved buffer")
                keys("ctrl+x", "Right")
                wait(lambda: "*scratch*" in xdo("getwindowname", main), "next buffer by prefix")
                keys("ctrl+x", "Left")
                wait(lambda: path.name in xdo("getwindowname", main), "previous buffer by prefix")
                click(260)
                wait(lambda: "*scratch*" in xdo("getwindowname", main), "click the second tab")
                keys("ctrl+shift+u", "4", "e", "2")
                click(60)
                wait(lambda: path.name in xdo("getwindowname", main), "click the file tab")
                keys("question")
                click(197)
                dialog = wait(lambda: window("^Save changes$"), "confirm closing a dirty tab")[0]
                xdo("windowfocus", "--sync", dialog)
                keys("Escape")
                wait(lambda: not window("^Save changes$"), "cancel tab close")
                xdo("windowfocus", "--sync", main)
                keys("ctrl+s")
                contents("中文!😀initial\r\nZ?")
                keys("ctrl+z", "ctrl+s")
                contents("中文!😀initial\r\nZ")
                click(260)
                wait(lambda: "*scratch*" in xdo("getwindowname", main), "switch to a clean tab")
                click(407)
                wait(lambda: path.name in xdo("getwindowname", main), "close the clean tab")
                # The two panes share text, but moving point in the right
                # one must not move the marker of the left one.
                keys("ctrl+x", "3", "ctrl+x", "o", "ctrl+Home", "ctrl+x", "o", "exclam", "ctrl+s")
                contents("中文!😀initial\r\nZ!")
                keys("ctrl+z", "ctrl+s")
                contents("中文!😀initial\r\nZ")
                keys("ctrl+x", "o", "ctrl+shift+n")
                wait(lambda: "*scratch*" in xdo("getwindowname", main), "new buffer on the right")
                keys("ctrl+shift+u", "4", "e", "2")
                click(100, 98)
                wait(lambda: path.name in xdo("getwindowname", main), "select the left pane")
                keys("ctrl+End", "exclam", "ctrl+s")
                contents("中文!😀initial\r\nZ!")
                keys("ctrl+z", "ctrl+s")
                contents("中文!😀initial\r\nZ")
                drag_border(493, 150, -40, 0)
                click(400, 100)
                wait(lambda: "*scratch*" in xdo("getwindowname", main), "move the vertical divider")
                # All four moves in a single drag form one layout edit.
                keys("ctrl+c", "w", "u")
                click(400, 100)
                wait(lambda: path.name in xdo("getwindowname", main), "undo the whole drag")
                keys("ctrl+c", "w", "r")
                click(400, 100)
                wait(lambda: "*scratch*" in xdo("getwindowname", main), "redo the drag")
                keys("ctrl+c", "w", "b")
                click(400, 100)
                wait(lambda: path.name in xdo("getwindowname", main), "balance the panes")
                click(610, 96)
                wait(lambda: "*scratch*" in xdo("getwindowname", main), "select the right pane")
                keys("ctrl+x", "0")
                wait(lambda: path.name in xdo("getwindowname", main), "delete the right pane")
                keys("ctrl+x", "2", "ctrl+x", "o", "ctrl+Tab")
                wait(lambda: "*scratch*" in xdo("getwindowname", main), "switch buffer below")
                click(115, 96)
                wait(lambda: path.name in xdo("getwindowname", main), "select the upper pane")
                drag_border(115, 398, 0, -40)
                click(115, 300)
                wait(lambda: "*scratch*" in xdo("getwindowname", main), "move the horizontal divider")
                keys("ctrl+x", "1")
                click(407)
                wait(lambda: path.name in xdo("getwindowname", main), "delete other windows and close scratch")
                # Two tabs fit between the overflow arrows at this width.
                xdo("windowsize", "--sync", main, 460, 430)
                labels = [xdo("getwindowname", main)]
                for _ in range(3):
                    keys("ctrl+shift+n")
                    wait(lambda: xdo("getwindowname", main) not in labels, "another new tab")
                    labels.append(xdo("getwindowname", main))
                for x, index in [(12, 1), (432, 2), (432, 3), (12, 1), (60, 0)]:
                    click(x)
                    wait(lambda: xdo("getwindowname", main) == labels[index], f"hidden tab {index}")
                keys("ctrl+End", "shift+Left", "shift+Left", "BackSpace", "ctrl+s")
                contents("中文!😀initial")
                keys("ctrl+z", "ctrl+s")
                contents("中文!😀initial\r\nZ")
                keys("ctrl+Home", "ctrl+Right", "ctrl+shift+Right", "x", "ctrl+s")
                contents("中文x\r\nZ")
                keys("ctrl+z", "ctrl+End", "shift+Home", "y", "ctrl+s")
                contents("中文!😀initial\r\ny")
                keys("ctrl+z", "ctrl+s")
                contents("中文!😀initial\r\nZ")
                # An editor argument must not multiply a committed Unicode
                # character. The preedit itself stays outside undo history.
                keys("ctrl+End", "ctrl+u", "3", "ctrl+shift+u", "4", "e", "2", "d", "Return", "ctrl+s")
                contents("中文!😀initial\r\nZ中")
                keys("ctrl+z", "ctrl+s")
                contents("中文!😀initial\r\nZ")
                keys("ctrl+shift+z", "ctrl+s")
                contents("中文!😀initial\r\nZ中")
                # Kill the first line and its CRLF as one entry. Move Z
                # with an Emacs mark, copy 中 with Meta and cut it again.
                line, original = "中文!😀initial\r\n", "中文!😀initial\r\nZ中"
                keys("ctrl+Home", "ctrl+k", "ctrl+k", "ctrl+End", "ctrl+y", "ctrl+s")
                contents("Z中" + line)
                keys("ctrl+Home", "ctrl+space", "ctrl+f", "ctrl+w", "ctrl+End", "ctrl+y", "ctrl+s")
                contents("中" + line + "Z")
                keys("ctrl+Home", "shift+Right", "alt+w", "ctrl+End", "ctrl+y", "ctrl+s")
                contents("中" + original)
                keys("ctrl+Home", "shift+Right", "shift+Delete", "ctrl+s")
                contents(original)

                # Explicit clipboard transfers enter the ring. A later
                # kill stays local, and M-y replaces only the pasted span.
                keys("ctrl+Home", "ctrl+shift+End", "ctrl+c", "ctrl+End", "ctrl+y", "ctrl+s")
                contents(original * 2)
                keys("ctrl+z", "ctrl+End", "Q", "shift+Left", "alt+w")
                keys("ctrl+End", "BackSpace", "ctrl+v", "alt+y")
                pick("^Kill ring$", "Q")
                xdo("windowfocus", "--sync", main)
                keys("ctrl+s")
                contents(original + "Q")
                keys("ctrl+z", "ctrl+s")
                contents(original * 2)
                keys("ctrl+End", "ctrl+u", "ctrl+y", "exclam", "ctrl+s")
                contents(original * 2 + "!Q")
                keys("ctrl+u", "2", "ctrl+z", "ctrl+s")
                contents(original * 2)
                keys("a", "ctrl+x", "ctrl+c")
                dialog = wait(lambda: window("^Save changes$"), "save confirmation")[0]
                xdo("windowfocus", "--sync", dialog)
                keys("Escape")
                wait(lambda: not window("^Save changes$"), "cancel close")
                contents("中文!😀initial\r\nZ中" * 2)
                xdo("windowfocus", "--sync", main)
                keys("ctrl+x", "ctrl+c")
                dialog = wait(lambda: window("^Save changes$"), "save again")[0]
                xdo("windowfocus", "--sync", dialog)
                keys("Return")
                contents("中文!😀initial\r\nZ中" * 2 + "a")
            else:
                keys("alt+x")
                pick("^M-x$", "set-frame-font")
                pick("^Font family", "Monospace-18")
                xdo("windowfocus", "--sync", main)
                keys("alt+x")
                pick("^M-x$", "set-font-weight")
                pick("^Font weight", "semibold")
                xdo("windowfocus", "--sync", main)
                keys("ctrl+equal", "ctrl+minus", "ctrl+0")
                keys("Tab", "Down", "End", "exclam", "ctrl+s")
                contents("* First\nbody\n** Child\ntext\n* Next!\n")
                keys("ctrl+Return", "ctrl+s")
                contents("* First\nbody\n** Child\ntext\n* Next!\n* \n")
                keys("ctrl+slash", "ctrl+s")
                contents("* First\nbody\n** Child\ntext\n* Next!\n")
                keys("alt+x")
                pick("^M-x$", "org-capture")
                pick("^Org capture", "t")
                wait(lambda: "CAPTURE-" in xdo("getwindowname", main), "the narrowed Org draft")
                xdo("windowfocus", "--sync", main)
                keys("t", "e", "s", "t", "ctrl+Home", "End", "exclam", "ctrl+c", "ctrl+c")
                contents("* First\nbody\n** Child\ntext\n* Next!\n* TODO test!\n")
                wait(lambda: "CAPTURE-" not in xdo("getwindowname", main), "finish capture")
                keys("ctrl+x", "3", "ctrl+x", "o", "ctrl+c", "shift+w")
                wait(lambda: "Workbench" in xdo("getwindowname", main), "Workbench")
                keys("ctrl+x", "2", "ctrl+x", "o", "ctrl+c", "z", "z")
                wait(lambda: "*REPL:" in xdo("getwindowname", main), "split Workbench and run Scheme")
                keys("ctrl+x", "o")
                wait(lambda: path.name in xdo("getwindowname", main), "left document")
                keys("ctrl+x", "o")
                wait(lambda: "Workbench" in xdo("getwindowname", main), "upper right Workbench")
                keys("ctrl+x", "o")
                wait(lambda: "*REPL:" in xdo("getwindowname", main), "lower right REPL")
                keys("ctrl+x", "k")
                wait(lambda: path.name in xdo("getwindowname", main), "close the bottom pane")
                keys("ctrl+x", "o")
                wait(lambda: "Workbench" in xdo("getwindowname", main), "return to Workbench")
                keys("q")
                wait(lambda: path.name in xdo("getwindowname", main), "return from Workbench")
                # q returns to the previous document and keeps Workbench
                # alive. Exercise the ordinary single-pane buffer history.
                keys("ctrl+x", "1", "ctrl+c", "t")
                wait(lambda: "*term:" in xdo("getwindowname", main), "the project shell")
                keys("ctrl+c", "ctrl+j", "ctrl+c", "ctrl+k")
                xdo("type", "--delay", 6, "printf ready > shell-ready")
                keys("Return")
                wait(lambda: (home / "shell-ready").is_file() and
                     (home / "shell-ready").read_text() == "ready", "shell input")
                keys("ctrl+c", "z", "z")
                wait(lambda: "*REPL:" in xdo("getwindowname", main), "a separate Scheme REPL")
                xdo("type", "--delay", 6, '(with-output-to-file "repl-ready" (lambda () (display (+ 20 22))))')
                keys("Return")
                wait(lambda: (home / "repl-ready").is_file() and
                     (home / "repl-ready").read_text() == "42", "Scheme REPL input")
                keys("ctrl+x", "k")
                wait(lambda: "*term:" in xdo("getwindowname", main), "the live shell")
                keys("ctrl+x", "k")
                wait(lambda: path.name in xdo("getwindowname", main), "return from terminal")
                path = home / "客户 file.txt"
                path.write_bytes(b"header\nanother\n")
                subprocess.run([exe.with_name("emacsclient"), "-s", server, "-n", "+2:3", path],
                               cwd=home, env=env, timeout=6, check=True)
                wait(lambda: path.name in xdo("getwindowname", main), "the client file")
                keys("exclam", "ctrl+s")
                contents("header\nan!other\n")
                path = home / "tabs.txt"
                row = "x" * 48 + "\na b\n\n"
                path.write_text("\t\t" + row)
                subprocess.run([exe.with_name("emacsclient"), "-s", server, "-n", path],
                               cwd=home, env=env, timeout=6, check=True)
                wait(lambda: path.name in xdo("getwindowname", main), "tab stops")
                for command in ("whitespace-mode", "whitespace-newline-mode", "indent-bars-mode"):
                    keys("alt+x")
                    pick("^M-x$", command)
                    xdo("windowfocus", "--sync", main)
                click(360, 94)
                keys("exclam", "ctrl+s")
                wait(lambda: "!" in path.read_text(), "hit after a tab")
                column = path.read_text().index("!") - 2
                assert 0 < column < len(row), path.read_text()
                keys("ctrl+z", "alt+x")
                pick("^M-x$", "untabify")
                xdo("windowfocus", "--sync", main)
                keys("ctrl+s")
                expanded = " " * 16
                contents(expanded + row)
                click(360, 94)
                keys("exclam", "ctrl+s")
                contents(expanded + row[:column] + "!" + row[column:])
                path = home / "补全.ml"
                prefix = "let deduplicate x = x\nlet deduced = 42\nded"
                path.write_text(prefix)
                subprocess.run([exe.with_name("emacsclient"), "-s", server, "-n", path],
                               cwd=home, env=env, timeout=6, check=True)
                wait(lambda: path.name in xdo("getwindowname", main), "OCaml completion buffer")
                keys("ctrl+End", "u")
                wait(lambda: "补全.ml *" in xdo("getwindowname", main), "completion prefix")
                xdo("sleep", ".45")
                keys("shift+Tab", "Tab", "ctrl+s")
                contents(prefix + "uplicate")
                keys("ctrl+z", "ctrl+s")
                contents(prefix + "u")
                path = home / "缩进.rkt"
                path.write_bytes(b"#lang racket\n(define (f v)\n(+ v 1))\n")
                subprocess.run([exe.with_name("emacsclient"), "-s", server, "-n", path],
                               cwd=home, env=env, timeout=6, check=True)
                wait(lambda: path.name in xdo("getwindowname", main), "Racket buffer")
                keys("ctrl+shift+a", "ctrl+alt+backslash", "ctrl+s")
                contents("#lang racket\n(define (f v)\n  (+ v 1))\n")
                keys("ctrl+Home", "Down", "ctrl+x", "ctrl+semicolon", "ctrl+s")
                contents("#lang racket\n;; (define (f v)\n  (+ v 1))\n")
                keys("ctrl+Home", "Down", "ctrl+space", "End", "ctrl+g", "alt+x")
                pick("^M-x$", "uncomment-region")
                xdo("windowfocus", "--sync", main)
                keys("ctrl+s")
                contents("#lang racket\n(define (f v)\n  (+ v 1))\n")
                path = home / "任务.md"
                path.write_bytes(b"- [ ] one\r\n- [ ] two")
                subprocess.run([exe.with_name("emacsclient"), "-s", server, "-n", path],
                               cwd=home, env=env, timeout=6, check=True)
                wait(lambda: path.name in xdo("getwindowname", main), "Markdown buffer")
                keys("ctrl+x", "h", "ctrl+c", "ctrl+c", "ctrl+s")
                contents("- [x] one\r\n- [x] two")
                keys("ctrl+Home", "ctrl+space", "End", "ctrl+c", "ctrl+c", "ctrl+s")
                contents("- [ ] one\r\n- [x] two")
                keys("ctrl+End", "Return", "x", "ctrl+s")
                contents("- [ ] one\r\n- [x] two\r\n- [ ] x")
                path = home / "代码.md"
                original = "~~~racket\r\n(display 1)\r\n~~~\r\n"
                path.write_bytes(original.encode())
                subprocess.run([exe.with_name("emacsclient"), "-s", server, "-n", path],
                               cwd=home, env=env, timeout=6, check=True)
                wait(lambda: path.name in xdo("getwindowname", main), "Markdown code")
                keys("ctrl+c", "apostrophe")
                wait(lambda: "Markdown Src racket" in xdo("getwindowname", main), "Racket source editor")
                keys("x", "ctrl+x", "ctrl+s", "y", "ctrl+c", "ctrl+k")
                wait(lambda: path.name in xdo("getwindowname", main), "return to Markdown")
                contents(original)
                keys("ctrl+s")
                contents(original.replace("(display", "x(display"))
                path = home / "wide.txt"
                path.write_bytes(b"x" * 350)
                subprocess.run([exe.with_name("emacsclient"), "-s", server, "-n", path],
                               cwd=home, env=env, timeout=6, check=True)
                wait(lambda: path.name in xdo("getwindowname", main), "long line")
                xdo("mousemove", "--window", main, 126, 94, "keydown", "Shift_L", "click",
                    "--repeat", 16, "--delay", 10, 5, "keyup", "Shift_L", "click", 1)
                keys("exclam", "ctrl+s")
                wait(lambda: path.read_bytes().find(b"!") >= 60, "click after horizontal scrolling")
                assert path.read_bytes().replace(b"!", b"") == b"x" * 350
                keys("ctrl+x", "ctrl+c")
            assert child.wait(timeout=6) == 0
        finally:
            if child.poll() is None:
                child.kill()
                child.wait()
