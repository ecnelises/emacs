# SPDX-License-Identifier: GPL-3.0-or-later
"""Optional differential checks against a pinned GNU ELPA source tree."""
import json
import os
from pathlib import Path
import subprocess


def mx(name):
    return b"\x1bx" + name.encode() + b"\r"


def upstream(home, source, forms):
    reference = Path(os.environ["ORG_SOURCE"]).resolve()
    script = r"""(progn (require 'org)
      (unless (and (string= (org-version) "9.8.13")
                   (file-in-directory-p (locate-library "org") (getenv "ORG_SOURCE")))
        (error "Expected GNU ELPA Org 9.8.13"))
      (with-temp-buffer
        (insert %s) (org-mode) (goto-char (point-min))
        (let ((inhibit-message t) (org-use-fast-todo-selection nil)) %s)))""" % (
            json.dumps(source, ensure_ascii=False), forms)
    return subprocess.check_output(
        [os.environ.get("GNU_EMACS", "emacs"), "-Q", "--batch", "-L", reference, "--eval", script],
        env=dict(os.environ, HOME=home, ORG_SOURCE=str(reference)), text=True, cwd=home)


def reference_edits(home, cases, setup=""):
    """Run many independent fixed Org command examples in a single GNU session.

    Each case is (document with | at point, Lisp form). Keep the reference
    editor out of the ordinary test dependency set. The caller also checks
    its own expected document so an unavailable reference cannot mask drift.
    """
    forms = []
    for source, command in cases:
        left, marker, right = source.partition("|")
        assert marker, source
        raw = json.dumps(left + right, ensure_ascii=False)
        forms.append(f"({raw} {1+len(left)} {command})")
    script = r"""(require 'json)
      (dolist (item '(%s))
        (with-temp-buffer
          (insert (car item)) (org-mode) (goto-char (nth 1 item))
          %s
          (eval (nth 2 item))
          (princ (json-encode-string (concat (buffer-substring-no-properties 1 (point))
                        "|" (buffer-substring-no-properties (point) (point-max)))))
          (terpri)))""" % ("\n".join(forms), setup)
    results = [json.loads(line) for line in upstream(home, "", script).splitlines()]
    assert len(results) == len(cases)
    return results
