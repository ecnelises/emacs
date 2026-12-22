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
