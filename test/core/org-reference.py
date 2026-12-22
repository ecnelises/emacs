# SPDX-License-Identifier: GPL-3.0-or-later
"""Print the command-name inventory for a trusted, local Org 9.8.13 tree.

    python3 test/core/org-reference.py GNU_EMACS ORG_SOURCE > org-commands.tsv

Run from the checkout after a daily build. No personal profiles or network.
An exact name match is a starting point for an interactive test only.
Append --extended to include optional modules outside the historical sample.
"""
from collections import Counter
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

gnu, org = sys.argv[1], Path(sys.argv[2]).resolve()
root = Path(__file__).resolve().parents[2]
modules = "org org-agenda org-attach org-archive org-capture org-clock org-footnote org-indent org-num org-refile org-table org-list org-id ob-core ob-tangle ox ox-html ox-md ox-ascii ox-beamer"
if sys.argv[3:] == ["--extended"]:
    modules += (" org-colview org-habit org-mouse org-inlinetask org-protocol org-feed org-timer org-plot"
                " ol-eshell org-tempo org-faces org-lint org-goto org-mobile org-attach-git org-ctags"
                " ox-icalendar ox-odt ox-texinfo ox-org ox-man ox-koma-letter ob-lob ob-ref")
elif sys.argv[3:]:
    raise SystemExit("Usage: org-reference.py GNU_EMACS ORG_SOURCE [--extended]")
reference = r"""(progn
  (mapc #'require '(%s))
  (unless (and (string= (org-version) "9.8.13") (string-match-p "9.8.13-e24d7f" (org-version nil t))
               (file-in-directory-p (locate-library "org") (getenv "ORG_SOURCE")))
    (error "Wrong reference. Use the pinned GNU ELPA release"))
  (mapatoms
   (lambda (symbol)
     (when (and (string-prefix-p "org-" (symbol-name symbol)) (commandp symbol)
                (not (autoloadp (symbol-function symbol))))
       (let ((file (symbol-file symbol 'defun)))
         (when (and file (file-in-directory-p file (getenv "ORG_SOURCE")))
           (princ (concat (file-name-base file) "\t" (symbol-name symbol) "\n"))))))))""" % modules
rev = r"""
(import (chezscheme))
(library-extensions (cons '(".scm" . ".fasl") (library-extensions)))
(library-directories (cons (caddr (command-line)) (library-directories)))
(load-shared-object (cadr (command-line)))
(import (cf native) (cf runtime))
(define base (load-editor-profile (caddr (command-line))))
(for-each (lambda (entry) (display (vector-ref (car entry) 0)) (newline))
          (append base (runtime-ref 'commands)))
"""


def run(*command):
    return subprocess.check_output(command, env=env, text=True, cwd=root).splitlines()


with tempfile.TemporaryDirectory() as tmp:
    env = dict(os.environ, HOME=tmp, XDG_CONFIG_HOME=tmp, ORG_SOURCE=str(org),
               CHEZ_EDITOR_STATE="off", CHEZ_EDITOR_PROFILE=str(root / "scheme/init.scm"))
    tmp_script = Path(tmp) / "inventory.scm"
    tmp_script.write_text(rev)
    source = run(gnu, "-Q", "--batch", "-L", org, "--eval", reference)
    tests = json.loads("\n".join(run("ctest", "--preset", "daily", "--show-only=json-v1")))
    chez, _, _, lib, _ = next(t["command"] for t in tests["tests"] if t["name"] == "core.chez-native")
    commands = set(run(chez, "--script", tmp_script, lib, root / "scheme"))
    assert "org-agenda" in commands and "org-mode" in commands
    totals = Counter()
    print("module\tcommand\tname_in_rev")
    for line in sorted(set(source)):
        module, command = line.split("\t")
        present = command in commands
        print(module, command, "yes" if present else "no", sep="\t")
        totals[present] += 1
    print(f"GNU ELPA Org 9.8.13   {sum(totals.values())} loaded commands   "
          f"{totals[True]} same names   {totals[False]} names missing in Rev", file=sys.stderr)
