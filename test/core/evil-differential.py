# SPDX-License-Identifier: GPL-3.0-or-later
"""Differential test. Pass --embedded REV SCHEME_DIR GNU_EMACS EVIL_DIR.

Use a trusted local checkout. No downloads and no personal profiles.
"""
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

from editor_pty import editor, save

ORACLE = r""";;; -*- lexical-binding: t; -*-
(require 'json)
(setq evil-want-integration nil evil-want-keybinding nil evil-undo-system 'undo-redo)
(require 'evil)
(setq evil-echo-state nil)
(defun check-one (spec)
  (let ((buf (generate-new-buffer "evil-oracle")) (kill-ring nil))
    (unwind-protect
        (progn
          (switch-to-buffer buf)
          (fundamental-mode)
          (insert (aref spec 0))
          (goto-char (1+ (aref spec 1)))
          (buffer-enable-undo)
          (evil-local-mode 1)
          (evil-normal-state)
          (let ((keys (vconcat (mapcar (lambda (x) (if (= x 27) 'escape x))
                                       (aref spec 2)))))
            ;; Emacs cannot start a recorder inside execute-kbd-macro.
            ;; For qa...q fixtures, run the body once and populate the
            ;; upstream register before exercising real @ and @@ playback.
            (when (eq (aref keys 0) ?q)
              (let* ((stop (cl-position ?q keys :start 2))
                     (body (cl-subseq keys 2 stop)))
                (execute-kbd-macro body)
                (evil-set-register (aref keys 1) body)
                (setq keys (cl-subseq keys (1+ stop)))))
            (execute-kbd-macro keys))
          (vector (buffer-string) (1- (point)) (symbol-name evil-state)))
      (kill-buffer buf))))
(princ (json-encode (mapcar #'check-one (json-read-file (pop command-line-args-left)))))
"""

FIXTURES = {
    "abc\nlong line\nxy": ["$j", "$jj", "$jjk", "$jhk", "v$>", "Vj<"],
    "  foo\nbar\nbaz": [">>", "<<", "2>>", ">G", "Vj>", "Vj2<", ">>j."],
    "abc\n123\n123\n123": [
        "yejl\x16G2p", "yyjl\x16jp", "yyjl\x16jP", "yejl\x16jP", "\x16jlyjjl\x16jp",
        "\x16jlyjjl\x16p", "\x16jlyjjjl\x16p",
    ],
    "xy\nz\n123\n123": ["j\x16kly2jl\x16jp", "yyjjl\x16jp", "yiwjjl\x16jp", "yiwjjl\x16jpu"],
    "one\n  two\nthree": [
        "\r", "2\r", "d\r", "2o!\x1b", "3Ofoo\x1b", "2ohey\x1b.", "jo!\x1b", "jO!\x1b",
        "iHi\x7f!\x1bu", "cwHi\x7f!\x1bu", "joX\x1bu",
    ],
    "abc (de(fg) hi) jk": [
        "di(", "da(", "ci(X\x1b", "wdi(", "w2di(", "f(2di(", "f(l2di)", "f(f(2di(", "f(f(3di(",
    ],
    "func() {\n    a();\n}": ["di{", "ci{!\x1b", "jdiB", "jyiBp"],
    "One.  Two!\nLine 2\n\nNext.  Last.\n\nEnd": [
        "}", "}}", "}{", "}j{", "d}", "dip", "dap", "}dip", "}dap", "}jdip", "}jdap", "2dip",
        "2dap", ")", "))", ")(", "dis", "das", ")dis", ")das", "d2is", "d2as", "cip!\x1b", "vipU",
    ],
    "one two three\nabc def ghi\nxyz xxx\nend": [
        "yiwWvep", "yiwWveP", "yiwWvepwP", "yyjVp", "yyjVP", "yiwjVp", "yyjvlp",
        "yyjvlP", "yiwWvep.", "yiwWvepu", "yiwWvepW.", "yiwWvePwp", "yyjVjp",
        "vljJ", "VjJ", "VjgJ", "vjjJ", "yyGVp",
    ],
    "abc\ndef\nghi\njkl\nmno": [
        "\x16jlIX\x1b", "\x16jlAX\x1b", "\x16jlcX\x1b", "\x16jlU", "\x16jlrX",
        "\x16jlIxyz\x1bjj.", "\x16jlD", "\x16jlCfoo\x1b", "VjAfoo\x1b", "vjlIfoo\x1b",
        "vjlAX\x1b", "vjlU", "vlrX", "vljd.", "vlcX\x1bj.", "VjcX\x1bj.", "vldu.",
        "g_", "g?iw", "g??", "g?G", "Vjg?", "vl\x1bjgvU", "\x16jlcX\x1bu",
    ],
    "abcdef\nghijkl\nmnop": [
        "Rfoo\x1b", "Rxxx\x7f\x1b", "3Rx\x1b", "Rxy\x1bu", "Rxy\x1bj.", "Rxy\x1b$`^",
        "lmaj`a", "lmaj'a", "llmaG`a", "jmaG'a", "R12345678\x1b", "2Rabc\x1b",
    ],
    "abc\ndef\nghi\n": ["\x16jld", "\x16jlyp", "l\x16jyP", "jll\x16khd", "\x16jjx"],
    "one two one\none": ["*", "*n", "*N", "#", "g*", "g#", "w#", "2*"],
    "one two three\nnext line\nlast line\n": [
        "qaxq@a", "qaxq2@a", "qaxq@a@@", "qadwq@a", "qbiX\x1bqj@b", "qafeqj@a",
        "w", "3w", "2d2w", "2dw", "d2w", "d$", "D", "dw", "cwHi\x1b", "ceHi\x1b",
        "c2wHi\x1b", "dw.", "iA\x1bw.", "vllld", "Vjd", "vwyP", "diw", "daw", "ciwA\x1b",
        "llb", "lldb", "2dd", "Gdd", "jdG", "jgg", "jlX", "ddp", "yyjp", "2yyP", "ywp",
        "~", "3~", "gUw", "guu", "J", "gJ", "Cyes\x1b", "rA", "3rA", "2x", "$x", "$a!\x1b",
        "ee", "e", "E", "G", "gg", "2G", "jA!\x1b", "oAnother\x1b", "OX\x1b", "2iHi\x1b",
        "fwte", "fe;", "to", "$Fh", "0", "^", "2$", "jdd", "yyp", "\"ayyj\"ap",
        "ccXXX\x1b", "VjU", "VjyGp", "vjld", "2j", "2wde", "2>>", "2J", "3J", "dgg", "Yp",
        "2xP", "sX\x1b", "wciwXX\x1b", "xw.", "yy2p", "llvhhx", "vld", "llD", "lD", "dwj.",
        "jjdgg", "wdw", "viwd", "wdiw", "lb", "llh", "dd", "wdaw", "3wdb", "lG", "llgg",
        "l2G", "lldd", "lljdd", "lljjdd", "lljj2dd", "Gk", "$j", "$jj", "$jk", "lljyyP",
        "$dd", "$yyP", "2ccXY\x1b", "llccXY\x1b", "yyGpk", "dwpl", "W", "g~w", "wvgU",
        "lC!\x1b", "llviwU", "wviwd", "wwviwu", "fediw", "jdtl", "wveU", "d2e", "clA\x1b",
        "llchX\x1b", "2xiA\x1b", "lldw", "ywP", "lge", "l$h", "y$P", "J.", "jj>>", "j<<",
        "2wdiw", "2wdaw", "wD", "wllcwXX\x1b", "wvleydw", "l3x.", "vd", "$s!\x1b", "$rA",
        "ohello\x1b.", "i!\x1b.", "0i!\x1b.", "dwP", "d3w", "2wcw!\x1b", "3wdd", "2w2dw",
        "$b", "gUU", "g~~", "4lciwXXX\x1b", "vllrA", "yiwwep", "Vj>", "Vj<", "jjdd", "JjJ",
        "oQ\x1bu", "cwX\x1bu", "ix\x1bu", "Jx", "y2wP",
    ],
    "abc漢字かな 中文 abc-123\n": [
        "w", "W", "e", "E", "dw", "de", "cwX\x1b", "diw", "daw", "2w", "3w", "2e", "llw",
        "llb", "f字", "l$", "e~",
    ],
    "(a b) \"hi\" end": [
        "wdi(", "wda(", "wci(Hi\x1b", "wdi\"", "fediw", "f\"da\"", "f\"lyi\"P", "dw", "dW",
        "dw.", "dw...", "W", "3w", "dwP", "de", "dE", "2dW", "%", "d%",
    ],
}


def check(pair):
    (src, _, keys), (result, point, state) = pair
    assert state == "normal", (keys, state)
    with TemporaryDirectory() as tmp:
        path = Path(tmp) / "evil.txt"
        with editor(path, src, "(import (cf runtime)) (set-default! 'evil-mode #t)") as (send, _):
            # Insert a sentinel to make the real endpoint observable in
            # the saved bytes. C-g avoids a PTY's ESC/Meta ambiguity.
            send(keys.replace("\x1b", "\x07").encode() + b"i@" + save, b"Saved")
            observed = path.read_bytes().decode()
            expected = result[:point] + "@" + result[point:]
            if observed != expected:
                return keys, observed, expected


if __name__ == "__main__":
    gnu, evil = sys.argv[4:]
    cases = [(s, 0, key) for s, keys in FIXTURES.items() for key in keys]
    assert len(cases) == len(set(cases))
    with TemporaryDirectory() as tmp:
        program = Path(tmp) / "oracle.el"
        program.write_text(ORACLE)
        inputs = Path(tmp) / "cases.json"
        inputs.write_text(json.dumps(cases))
        results = json.loads(subprocess.check_output(
            [gnu, "-Q", "--batch", "-L", evil, "-l", program, inputs], text=True))
    assert len(results) == len(cases)
    with ThreadPoolExecutor(4) as pool:
        errors = list(filter(None, pool.map(check, zip(cases, results))))
    for error in errors:
        print(repr(error))
    print(f"{len(cases) - len(errors)}/{len(cases)} Evil text and point comparisons matched")
    sys.exit(bool(errors))
