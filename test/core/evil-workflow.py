# SPDX-License-Identifier: GPL-3.0-or-later
"""Replay assertions imported from evil-tests.el through the real terminal."""
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import re
from tempfile import TemporaryDirectory

from editor_pty import editor, cancel

PROFILE = "(import (cf runtime)) (set-default! 'evil-mode #t)\n"


def descriptor(text):
    m = re.search(r"\[([^\[\]]?)\]", text)
    if not m:
        return text, None
    return text[:m.start()] + m[1] + text[m.end():], m.start()


def replay(case):
    name, index, before, keys, after = case
    source, initial = descriptor(before)
    result, point = descriptor(after)
    profile = PROFILE
    if name == "evil-test-shift" and index in (2, 4, 6):
        profile += "(set-default! 'evil-start-of-line #t)"
    if name == "evil-test-global" and index in (9, 10):
        policy = "sensitive" if index == 9 else "insensitive"
        profile += f"(set-default! 'evil-ex-search-case '{policy})"
    if name == "evil-test-ex-visual-char-range" and index in (3, 4):
        profile += "(set-default! 'evil-ex-visual-char-range #t)"
        if index == 4:
            profile += "(set-default! 'evil-visual-char 'exclusive)"
    events = keys.encode()
    if "<" in source and ">" in source:
        # Characterwise visual descriptor with point at either end.
        lo, hi = source.index("<"), source.index(">") - 2
        source = source.replace("<", "").replace(">", "")
        anchor, direction = (hi, b"h") if initial == lo + 1 else (lo, b"l")
        initial = anchor
        events = b"v" + direction * (hi - lo) + events
    if initial:
        events = b"\x1bgc" + str(initial + 1).encode() + b"\r" + events
    if name in ("evil-test-word-objects", "evil-test-word-objects-cjk",
                "evil-test-quote-objects", "evil-test-paren-objects",
                "evil-test-visual-paste", "evil-test-ex-search-next+previous-match") and "<" in result:
        # Compare both endpoints and active point. Deleting the object
        # alone would miss a reversed selection or a one-character drift.
        profile += """
(import (cf extensions))
(evil-define-command! 'read-selection "Report selection"
  (lambda (ctx)
    (let-values (((p m) (ctx 'selection)))
      (let ((s (format "~a ~a ~a ~a" (min p m) (max p m) (caddr (buffer-value 'evil-visual))
                       (ctx 'view 'read 0 (ctx 'view 'size)))))
        (ctx 'apply (vector (vector 0 (ctx 'view 'size) s)) 0 #f)))))
(evil-define-key! 'visual "Q" 'read-selection)
"""
        lo, hi = result.index("<"), result.index(">") - 1
        text = result.replace("<", "").replace(">", "")
        result = f"{lo} {hi} {point - 1} {text}"
        events += b"Q"
    elif point is not None:
        # Disable Evil without moving point, even in the middle of Replace.
        events += b"\x1bxevil-local-mode\r@"
        result = result[:point] + "@" + result[point:]
    with TemporaryDirectory() as tmp:
        with editor(Path(tmp) / "evil.txt", source, profile) as (_, check):
            try:
                check(events, result)
            except AssertionError as e:
                return name, index, str(e)[:300]


cases = json.loads(Path(__file__).with_name("evil-upstream.json").read_text(encoding="utf-8"))["cases"]
with ThreadPoolExecutor(3) as pool:
    errors = list(filter(None, pool.map(replay, cases)))
for error in errors:
    print(error)
print(f"{len(cases) - len(errors)}/{len(cases)} imported Evil assertions matched")
assert not errors

# Hand translations use actual recording in place of evil-set-register.
# Undo the setup when the upstream test starts with a preloaded register.
def check_point(before, events, after, profile=""):
    result, point = descriptor(after)
    assert point is not None
    with TemporaryDirectory() as tmp:
        with editor(Path(tmp) / "evil.txt", before, PROFILE + profile) as (_, check):
            check(events + b"i@" + cancel, result[:point] + "@" + result[point:])


# Terminal escape sequences must continue a motion even in a pending operator.
check_point("one\n  two\nthree", b"\r", "one\n  [t]wo\nthree")
check_point("one\ntwo\nthree", b"d\x1b[B", "[t]hree")
check_point("one", b"v\x1b[Cd", "[e]")
check_point("one", b"\x1b[3~", "[n]e")
check_point("one", b"iHi\x7f!\x07u", "[o]ne")
check_point("one", b"cwHi\x7f!\x07u", "[o]ne")
check_point("one", b"iHello\rThere\x07u", "[o]ne")
check_point("one\r\ntwo", b"2o!\x07", "one\r\n!\r\n[!]\r\ntwo")
check_point("  abc\n    xyz", b"2o!\x07", "  abc\n  !\n  [!]\n    xyz")
check_point("  abc\n    xyz", b"o!\x07", "  abc\n[!]\n    xyz",
            "(set-default! 'electric-indent-mode #f)")

for keys in (b"=G", b"j==", b"Vj="):
    with TemporaryDirectory() as tmp:
        with editor(Path(tmp) / "main.c", "int main() {\nreturn 0;\n}", PROFILE) as (_, check):
            check(keys, "int main() {\n  return 0;\n}")
for keys in (b"o", b"jO"):
    with TemporaryDirectory() as tmp:
        with editor(Path(tmp) / "main.py", "if True:\n    pass", PROFILE) as (_, check):
            check(keys + b"x = 1" + cancel, "if True:\n    x = 1\n    pass")

check_point("foo", b">>", "[ ] foo", "(set-default! 'evil-shift-width 2)")
check_point("  foo", b">>", "[ ]     foo", "(set-default! 'evil-shift-round #f)")
check_point("foo", b"i\x14x\x07u", "[f]oo")

# Emacs state returns to the originating state, including Insert.
check_point("abcdef", b"\x1ax\x1a", "x[a]bcdef")
check_point("abcdef", b"i\x1aX\x1aY\x07", "X[Y]abcdef")
check_point("abcdef", b'"ayiwA \x12a\x07', "abcdef abcde[f]")
check_point("abcdef", b'\x1bxevil-mixed-mode\rlia\x01X\x07', "[X]aabcdef")

# The prefix is local to Normal state. In Insert a C-w deletes a word.
check_point("abcdef", b"\x17v\x17w\x17=\x17olx", "a[c]def")
check_point("one two", b"A\x17X\x07", "one [X]")
check_point("one two three", b"i\x0fdwX\x07", "[X]two three")
check_point("abcdef", b"I\x0fx\x0fA!\x07", "bcdef[!]")
check_point("abcdef", b"i\x0f$!\x07", "abcdef[!]")
check_point("abcdef", b"i\x0fRfoo\x07", "fo[o]def")

check_point("one\ntwo\nthree", b"jzzztzbH", "[o]ne\ntwo\nthree")
check_point("one\ntwo\nthree", b"2\x04", "one\ntwo\n[t]hree")
# Closing a pane keeps shared edits alive. Switching between panes with
# different documents must save the right one, even for paths with spaces.
with TemporaryDirectory() as tmp:
    root = Path(tmp)
    other = root / "other file.txt"
    other.write_text("abc")
    with editor(root / "main.txt", "main", PROFILE) as (send, check):
        send(b":vs other file.txt\r", b"other file.txt")
        send(b"i!\x07\x17l", b"Other pane")
        check(b"i?\x07", "?main")
        send(b"\x17h:wq\r", b"Pane closed")
        assert other.read_text() == "!abc"
        check(b":b other file.txt\ri@\x07", "@!abc", other)
        check(b":e main.txt\ri+\x07", "+?main")
for split, move, close in ((b"v", b"l", b":q\r"), (b"s", b"j", b"\x17q")):
    with TemporaryDirectory() as tmp:
        with editor(Path(tmp) / "main.txt", "main", PROFILE) as (send, check):
            send(b"\x17" + split, b"C-x o other pane")
            send(b"i!\x07\x17" + move, b"Other pane")
            send(close, b"Pane closed")
            check(b"", "!main")

for close_keys in (b"ZZ", b":wq\r", b":x\r"):
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        other = root / "other.txt"
        other.write_text("abc")
        with editor(root / "main.txt", "main", PROFILE) as (send, check):
            send(b"\x18\x06" + bytes(other) + b"\r", b"other.txt")
            send(b"i!\x07" + close_keys, b"Buffer closed")
            assert other.read_text() == "!abc"
            check(b"i?\x07", "?main")

# The dashboard must expose the same session toggles and theme commands.
with TemporaryDirectory() as tmp:
    with editor(Path(tmp) / "workbench.txt", "abc") as (send, check):
        send(b"\x03W", b"Workbench")
        send(b"\x1bxpreview-theme\rsolarized-dark\r", b"Theme solarized-dark (preview)")
        send(b"\x1bxreset-theme\r", b"Theme lacold-rainbow-light")
        send(b"\x1bxevil-mixed-mode\r", b"Evil mixed")
        send(b"q", b"Cancelled")
        check(b"lia\x01X\x07", "Xaabc")

# A personal custom.scm loaded by init.scm may opt out per major mode.
with TemporaryDirectory() as tmp:
    root = Path(tmp)
    (root / "custom.scm").write_text("""
(import (only (cf extensions) set-default! mode-default!))
(set-default! 'evil-mode #t)
(set-default! 'evil-disable-insert-state-bindings #t)
(mode-default! 'org 'evil-initial-state 'emacs)
(set! workbench-theme 'lacold-rainbow-light)
""")
    personal = """
(define workbench-theme 'lacold-blue-light)
(load (path-build (path-parent (car (command-line))) "custom.scm"))
(editor-theme! workbench-theme)
"""
    with editor(root / "mixed.org", "abc", personal) as (send, check):
        check(b"X\x1ax", "Xbc")
        check(b"ia\x01Y\x07", "YXabc")

# evil-test-kbd-macro, evil-test-append-to-kbd-macro
check_point("ab", b"qa3ax\x07qu0@a", "axx[x]b")
check_point("xxx", b"qarylqu\x15@a", "yy[y]")
check_point("", b"qaainserted text\x07qqAa appended text\x07quu@a",
            "inserted text appended tex[t]")

# evil-test-undo-kbd-macro. A motion that fails stops the remaining
# repetitions. Undo once for playback and once for recording.
check_point("line 1\nline 2\nline 3\nline 4", b"qqjddq2@quu", "line 1\n[l]ine 2\nline 3\nline 4")
check_point("fofof", b"qalxq2@auu", "f[o]fof")
check_point("line 1\nline 2\nline 3", b"Gqakxq2@auu", "line 1\n[l]ine 2\nline 3")

# evil-test-jump, cross-file case, using find-file instead of gf.
with TemporaryDirectory() as tmp:
    a, b, c = [Path(tmp) / name for name in ("a.txt", "b.txt", "c.txt")]
    b.write_text("evil-cc\n\nthis is b")
    c.write_text("this is c")
    with editor(a, "evil-bb\n\nthis is a", PROFILE) as (_, check):
        check(b"\x18\x06b.txt\r\x18\x06c.txt\r\x0f\x0fi!" + cancel, "!evil-bb\n\nthis is a")
        check(b"\t\ti?" + cancel, "?this is c", c)

# evil-test-ex-parse-ranges. Assert the actual selected text instead of
# comparing the internal Elisp AST.
lines = "A\nB\nC\nD\nE\nF\n"
check_point(lines, b":3,1d\ryes\r", "A\n[C]\nD\nE\nF\n")
check_point(lines, b":2;.+1d\r", "A\n[D]\nE\nF\n")
check_point(lines, b":2,.+1d\r", "A\n[C]\nD\nE\nF\n")
check_point(lines, b":5,4+2-7-3+10-d\r", "A\nB\nC\nD\n[F]\n")
check_point(lines, b"4Gma:'a-2,$-1d\r", "A\n[F]\n")
check_point(lines, b":/B/+1,/E/-1d\r", "A\nB\n[E]\nF\n")
check_point(lines, b"G:?C?,?E?d\r", "A\nB\n[F]\n")
check_point("abcdef", b"lmallmb:\x60a,\x60bd\r", "a[e]f")
check_point("abcdef", b"Rxyz\x07:\x60[,\x60]d\r", "[d]ef")
check_point("1\n 2\n  3\n   4\n    5\n", b":4\r:2\r", "1\n [2]\n  3\n   4\n    5\n",
            "(set-default! 'evil-start-of-line #t)")

# Rev regressions. Nested calls resolve at playback time, obey one shared
# depth budget and one undo boundary, and never expand while recording.
check_point("abcdef", b"qaxqqb@aq2@b", "[e]f")
check_point("abcdef", b"qaxqqb@aq2@bu", "[c]def")
check_point("abcdef", b"qaxqqb@aqqalq@b", "cd[e]f")
with TemporaryDirectory() as tmp:
    with editor(Path(tmp) / "evil.txt", "abc", PROFILE) as (send, check):
        send(b"qa@aq@a", b"Macro nesting exceeds 32")
        check(b"x", "bc")
check_point("abc", b"Rxy\x7fz\x07u", "[a]bc")
check_point("你好😀\r\nnext", "R中文Z".encode() + b"\x7f\x07", "中[文]😀\r\nnext")
check_point("abc\ndef", b"G\x183:clearjumps\r\x18o\x0f", "[a]bc\ndef")
check_point("abc\ndef", b"GggoXYZ\x07\x0f", "abc\nXYZ\n[d]ef")
check_point(lines, b"G:ju\r\r", "[A]\nB\nC\nD\nE\nF\n")
check_point(lines, b"6G:clearjumps\r\x0f", "A\nB\nC\nD\nE\n[F]\n")

API = """
(import (cf extensions))
(evil-define-motion! 'two-step "Q" 'exclusive (lambda (v p n) (min (v 'size) (+ p (* n 2)))))
(evil-define-operator! 'upper-case "Z" (lambda (s type) (string-upcase s)))
(evil-define-text-object! 'pipe "|" (lambda (v p n around?)
  (define (scan q d)
    (if (equal? "|" (v 'read q (+ q 1))) q (scan (+ q d) d)))
  (cons (+ (scan p -1) (if around? 0 1)) (+ (scan p 1) (if around? 1 0)))))
(evil-ex-define-cmd! "up[per]" (lambda (ctx a b type arg)
  (ctx 'apply (vector (vector a b (string-upcase (ctx 'view 'read a b)))) a #f)))
(evil-define-state! 'test "T")
(evil-define-key! 'normal "K" 'evil-test-state)
(evil-define-key! 'test "J" 'evil-forward-char)
(evil-define-command! 'custom-jump "Jump" (lambda (ctx)
  (evil-set-jump!) (ctx 'move 3 #f) "Jumped"))
(evil-define-key! 'normal "H" 'custom-jump)
"""
# evil-test-text-object-macro, pipe delimiter change
check_point("| foo | aoeu | bar |", b"11lci|testing\x07", "| foo |testin[g]| bar |", API)
check_point("| foo | aoeu | bar |", b"11lda|", "| foo [ ]bar |", API)
check_point("abcdef", b"2dQ", "[e]f", API)
check_point("abcdef", b"ZQ", "[A]Bcdef", API)
check_point("abcdef", b"KJ\x07", "a[b]cdef", API)
check_point("abcdef", b"H\x0f", "[a]bcdef", API)
check_point("ab\ncd\nef", b":1,2up\r", "[A]B\nCD\nef", API)

# Hooks run in order. Unloading an extension removes state maps and callbacks.
HOOKS = """
(import (cf extensions))
(define log "")
(define-extension! 'jump-test
  (lambda ()
    (evil-jump-hook! 'evil-jumps-pre-jump-hook (lambda () (set! log (string-append log "p"))))
    (evil-jump-hook! 'evil-jumps-post-jump-hook (lambda () (set! log (string-append log "q"))))
    (evil-define-key! '(normal visual) "Q" 'evil-delete-char)))
(evil-define-command! 'report-jumps "Hooks" (lambda (ctx) (insert! log)))
(evil-define-command! 'stop-jumps "Unload" (lambda (ctx) (unload-extension! 'jump-test)))
(evil-define-key! 'normal "K" 'report-jumps)
(evil-define-key! 'normal "H" 'stop-jumps)
"""
with TemporaryDirectory() as tmp:
    with editor(Path(tmp) / "evil.txt", "abc\ndef", PROFILE + HOOKS) as (_, check):
        check(b"G\x0fH\tQK", "abc\npqdef")
