# SPDX-License-Identifier: GPL-3.0-or-later
"""Compare GNU global keyboard commands with the bundled Rev profile."""
from collections import defaultdict
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
GNU = r"""
(progn
 (princ (format "%s\n" emacs-version))
 (with-temp-buffer
  (fundamental-mode)
  (dolist (pair (accessible-keymaps (current-global-map)))
   (let ((prefix (car pair)))
    (unless (or (and (> (length prefix) 0)
                     (memq (aref prefix 0) '(menu-bar tool-bar tab-bar)))
                (seq-some #'consp prefix))
     (map-keymap
      (lambda (k v)
       (when (and (or (integerp k) (symbolp k)) (symbolp v) (commandp v))
        (let ((key (vconcat prefix (vector k))))
         (when (eq v (key-binding key))
          (princ (format "%s\t%s\n" v (key-description key)))))))
      (cdr pair)))))))
"""
REV = r"""
(import (chezscheme))
(load-shared-object #f)
(define root (cadr (command-line)))
(library-extensions (cons '(".scm" . ".fasl") (library-extensions)))
(library-directories (cons root (library-directories)))
(when (file-regular? (path-build root "editor.fasl")) (load (path-build root "editor.fasl")))
(import (cf native) (cf runtime))
(putenv "CHEZ_EDITOR_PROFILE" (path-build root "init.scm"))
(putenv "CHEZ_EDITOR_STATE" "off")
(define commands (load-editor-profile root))
(for-each (lambda (entry)
            (display (vector-ref (car entry) 0))
            (vector-for-each (lambda (key) (printf "\t~a" key)) (vector-ref (car entry) 2))
            (newline))
          (effective-commands commands 'audit 'fundamental))
"""
NON_KEY = re.compile(r"<[^>]*(?:mouse|wheel|drag-|touch-|pinch|scroll-bar|ns-|switch-frame|"
                     r"select-window|delete-frame|iconify-frame|make-frame-visible|text-conversion)")
# GNU's printed card also names commands that have no global key.
CARD = """recover-session revert-buffer query-replace-regexp ispell-region ispell-buffer
flyspell-mode visit-tags-table tags-search tags-query-replace shell list-input-methods
list-coding-systems prefer-coding-system name-last-kbd-macro insert-kbd-macro eval-region
load-library customize""".split()
# These are workflow hints, not claims of matching semantics.
RELATED = {
    "keyboard-quit": "C-g", "keyboard-escape-quit": "Esc or C-g",
    "universal-argument": "C-u", "negative-argument": "M--", "digit-argument": "M-0 … M-9",
    "save-buffers-kill-terminal": "quit-editor", "save-buffers-kill-emacs": "quit-editor",
    "newline": "RET / newline-indent", "electric-newline-and-maybe-indent": "newline-and-indent",
    "default-indent-new-line": "newline-and-indent", "delete-backward-char": "backward-delete-char",
    "delete-forward-char": "delete-char", "left-char": "backward-char", "right-char": "forward-char",
    "left-word": "backward-word", "right-word": "forward-word", "cycle-spacing": "just-one-space",
    "what-cursor-position": "describe-char", "describe-key-briefly": "describe-key",
    "describe-symbol": "describe-function / describe-variable", "about-emacs": "emacs-version",
    "describe-coding-system": "describe-current-coding-system", "recover-session": "recover-file / --recover",
    "customize": "edit-user-init-file", "load-library": "load-file (Scheme)",
    "shell": "term",
    "project-eshell": "project-shell", "project-execute-extended-command": "project-any-command",
    "xref-find-definitions": "find-definition", "xref-find-references": "find-references",
    "xref-go-back": "go-back", "add-global-abbrev": "define-global-abbrev",
    "add-mode-abbrev": "define-mode-abbrev", "dabbrev-completion": "dabbrev-expand",
    "kmacro-end-or-call-macro": "kmacro-end-and-call-macro", "kmacro-keymap": "C-x C-k prefix",
    "isearch-repeat-forward": "C-s during search", "isearch-repeat-backward": "C-r during search",
    "tab-new": "workbench-tab-new-for-project", "tab-switch": "tab-next / tab-previous",
    "menu-set-font": "set-frame-font", "global-text-scale-adjust": "text-scale-adjust",
    "list-directory": "dired", "buffer-menu-open": "ibuffer",
    "ns-open-file-using-panel": "find-file",
    "ns-write-file-using-panel": "write-file", "ns-find-file": "find-file",
}


def code(value):
    return "<code>" + value.replace("&", "&amp;").replace("<", "&lt;").replace(
        ">", "&gt;").replace("|", "&#124;").replace("\\", "&#92;") + "</code>"


def main(gnu, rev):
    version, *entries = subprocess.check_output(
        [gnu, "-Q", "--batch", "--eval", GNU], text=True).splitlines()
    bindings = defaultdict(set)
    for line in entries:
        name, key = line.split("\t")
        if not NON_KEY.search(key):
            bindings[name].add(key)
    global_count = len(bindings)
    key_count = sum(map(len, bindings.values()))
    for name in CARD:
        if name not in bindings:
            bindings[name].add("M-x " + name)
    with tempfile.TemporaryDirectory() as tmp:
        script = Path(tmp) / "keys.scm"
        script.write_text(REV)
        output = subprocess.check_output(
            [rev, "--script", script, ROOT / "scheme"], text=True)
    commands = {}
    for line in output.splitlines():
        name, *keys = line.split("\t")
        commands[name] = set(keys)
    groups = defaultdict(list)
    for name, keys in sorted(bindings.items()):
        if name in commands:
            label = "Registered" if keys & commands[name] else "Registered under other keys or by name"
            target = ", ".join(sorted(commands[name])) or "M-x " + name
        elif name in RELATED:
            label, target = "Related workflow or host key", RELATED[name]
        else:
            label, target = "No matching command identified", "—"
        groups[label].append(" | ".join([code(name), code(", ".join(sorted(keys))), code(target)]))
    print(f"""# GNU keyboard command audit

Generated by [rev-key-audit.py](../admin/rev-key-audit.py). See the
[workflow comparison](EDITOR-COMPARISON.md) for limitations and priorities.

GNU Emacs {version} supplied {key_count} distinct keyboard bindings for
{global_count} commands. The [GNU reference card](https://www.gnu.org/software/emacs/refcards/pdf/refcard.pdf)
adds {len(bindings) - global_count} names without a global binding. The comparison
uses {len(commands)} entries from the bundled Rev profile in Fundamental mode.

The inventory walks the global keymap under `-Q` and checks each named
interactive binding in a fresh Fundamental buffer. It excludes menus,
pointer and system events, ordinary character ranges and minor or major
mode maps. Platform keys and aliases are retained. The Rev column uses
the effective command registry. At least one identical key spelling
qualifies for **Registered**. Native accelerators and equivalent key
spellings can differ. A shared name does not establish behavior parity.

Regenerate from the repository root with a daily build and a GNU executable.

```sh
python3 admin/rev-key-audit.py /path/to/gnu-emacs out/daily/revemacs > scheme/GNU-KEYS.md
```""")
    for title in sorted(groups):
        print(f"\n## {title} ({len(groups[title])})\n")
        print("GNU command | GNU bindings | Rev keys or related workflow\n--- | --- | ---")
        print("\n".join(groups[title]))


if __name__ == "__main__":
    main(*sys.argv[1:])
