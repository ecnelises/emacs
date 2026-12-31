# SPDX-License-Identifier: GPL-3.0-or-later
"""Translate reviewed literal evil-test-buffer scenarios without loading the tests.

Usage: python3 admin/evil-test-import.py GNU_EMACS /path/to/evil-tests.el
"""
import hashlib
import json
from pathlib import Path
import subprocess
import sys

# Use the upstream reader for Elisp strings, control escapes and key vectors.
# Never eval test forms. Select the ordinal within the named ERT test so that
# setup functions, mode-specific bindings and special cursors can be reviewed.
READER = r"""
(progn
 (require 'json)
 (defvar found nil)
 (defun collect (test form)
   (when (consp form)
     (if (eq (car form) 'evil-test-buffer)
         (let ((n (setq ordinal (1+ ordinal))) (args (cdr form)) steps)
           (when (stringp (car args))
             (let ((before (pop args)))
               (while (and (consp (car args)) (stringp (cadr args))
                           (cl-every (lambda (x) (or (stringp x) (vectorp x))) (car args)))
                 (push (vector (vconcat (apply #'append (mapcar (lambda (s) (append s nil)) (pop args))))
                               (pop args)) steps))
               (when steps (push (vector test n before (vconcat (reverse steps))) found)))))
       (while (consp form) (collect test (car form)) (setq form (cdr form))))))
 (require 'cl-lib)
 (with-temp-buffer
   (insert-file-contents (pop command-line-args-left))
   (condition-case nil
       (while t
         (let ((form (read (current-buffer))))
           (when (eq (car-safe form) 'ert-deftest)
             (setq ordinal 0)
             (collect (symbol-name (cadr form)) form))))
     (end-of-file nil)))
 (princ (json-encode (reverse found))))
"""
SELECT = {
    "next-mark": [1], "evil-set-col-0-mark-test": [1],
    "evil-delete-marks-test": [1], "evil-automatic-marks-test": [1],
    "repeat-visual-line": [1], "repeat-visual-char": [1, 2],
    "replacement": range(1, 9), "jump": [1, 2, 3],
    "shift": range(1, 9), "insert-with-count": [1], "cmd-replace-char": [1],
    "append-with-count": [1],
    "execute-in-normal-state": [8, 10],
    "global": [*range(1, 8), *range(9, 13)],
    "ex-sort": [*range(1, 6), *range(7, 13)],
    "join": [1, *range(3, 12)], "substitute": [1, 2], "visual-paste": [1, 2, 7, 8, 9],
    "forward-word-begin-cjk": range(1, 73), "forward-word-end-cjk": range(1, 73),
    "backword-word-begin-cjk": range(1, 73), "backword-word-end-cjk": range(1, 73),
    "word-objects-cjk": range(1, 145),
    "word-objects": [1, 2, 3, 4, *range(9, 20)],
    "open-above": [1], "open-below": [1],
    "open-above-with-count": [1], "open-below-with-count": [1],
    "repeat-open-above": range(1, 5), "repeat-open-below": range(1, 5),
    "ex-search-next+previous-match": range(1, 6),
    "quote-objects": range(1, 6), "paren-objects": [*range(5, 13), *range(23, 30)],
    "forward-paragraph": range(1, 5), "backward-paragraph": range(1, 5),
    "forward-sentence": range(1, 5), "backward-sentence": range(1, 5),
    "ex-visual-char-range": range(1, 5),
    "insert": [1], "append": [1], "append-line": [1],
    "repeat-insert-line": range(1, 5), "repeat-append-line": range(1, 5),
    "operator-set-marks": [1, 3, 4], "undo-jump": [1], "operator-0": [1],
    "ex-substitute-replacement": [*range(1, 11), *range(14, 23)],
    "ex-repeat": [1, 2, 3], "ex-repeat2": [1, 2, 3],
    "ex-repeat-substitute-replacement": range(1, 15),
    "ex-search-pattern-offset": [1, 2, 3], "ex-search-offset": range(1, 6),
    "ex-search-repeat": range(1, 8), "ex-search-word": [4], "ex-search": [1, 2, 3, 4, 7],
    "find-char": range(1, 5), "find-char-backward": range(1, 5),
    "black-hole-register": [1, 2], "change-word": range(1, 5),
    "delete-line": [1, 2, 5], "end-of-line": [1, 2], "invert-char": [1, 2],
    "repeat-insert": range(1, 5), "repeat-append": range(1, 5),
}
EVENTS = {"escape": "\x07", "return": "\r", "left": "\x1b[D", "right": "\x1b[C",
          "backspace": "\x7f", "tab": "\t", "delete": "\x1b[3~"}


def generate(gnu, source):
    digest = hashlib.sha256(Path(source).read_bytes()).hexdigest()
    if digest != "4a8ab36d7fed756e2aa05d4332d24e7f103f29047cd4dfcfb62db88adfb0e1a5":
        raise ValueError("Review test ordinals and setup before updating the pinned Evil revision")
    rows = json.loads(subprocess.check_output(
        [gnu, "-Q", "--batch", "--eval", READER, source], text=True))
    cases = []
    for name, n, before, steps in rows:
        if n not in SELECT.get(name.removeprefix("evil-test-"), []):
            continue
        seq = ""
        for keys, expected in steps:
            seq += "".join(chr(k) if isinstance(k, int) else EVENTS[k] for k in keys)
            # These upstream assertions inspect incremental prompt previews.
            # Commit the prompt before checking point in the terminal.
            if (name == "evil-test-ex-sort" or (name == "evil-test-global" and n == 4)
                    or (name == "evil-test-join" and n >= 3)
                    or (name == "evil-test-ex-search-offset" and n <= 3)
                    or (name == "evil-test-ex-search-repeat" and n >= 6)):
                seq += "\r"
            cases.append([name, n, before, seq, expected])
    assert len(set((r[0], r[1]) for r in cases)) == sum(map(len, SELECT.values()))
    target = Path(__file__).resolve().parents[1] / "test/core/evil-upstream.json"
    target.write_text('{\n  "license": "GPL-3.0-or-later",\n'
                      '  "source": "emacs-evil/evil@76e094309f615594ced89afa7b32c2051715b402/evil-tests.el",\n'
                      '  "authors": "Vegard Øye and Evil contributors",\n  "cases": [\n'
                      + ",\n".join("    " + json.dumps(row, ensure_ascii=False).replace("\x7f", "\\u007f") for row in cases)
                      + "\n  ]\n}\n", encoding="utf-8")


if __name__ == "__main__":
    generate(*sys.argv[1:])
