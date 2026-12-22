# SPDX-License-Identifier: GPL-3.0-or-later
"""Use the effective keymap, M-x minibuffer, Scheme extension bridge and real prefix timer."""
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import cancel, editor, undo

mx, evaluate, cx, cc = b"\x1bx", b"\x1b:", b"\x18", b"\x03"

with TemporaryDirectory() as tmp:
    path = Path(tmp) / "test.txt"
    with editor(path, "alpha") as (send, check):
        send(cx, b"? all bindings")
        send(b"p", b"C-x p  ")
        send(cancel, b"Cancelled")
        check(b"!", "!alpha")
        check(undo, "alpha")
        send(mx + b"which-key-mode\r", b"Which-Key off")
        send(mx + b"which-key-mode\r", b"Which-Key on")
        send(cx + b"?", b"Filter: ")
        send(cancel, b"Cancelled")
        check(mx + b"end-of-buf\t\r!", "alpha!")
        check(mx + b"b-o-b\r?", "?alpha!")
        check(b"\x1b>" + mx + b"\x1bp\r#", "#?alpha!")
        # Repair a typo in place and recall kill-ring text in a prompt.
        check(mx + b"end-of-bufxer\x1b[D\x02\x02\x04f\r!", "#?alpha!!")
        check(undo, "#?alpha!")
        send(mx + b"bogus\x1bp", b"Filter: end-of-buffer")
        send(b"\x1bn", b"Filter: bogus")
        send(cancel, b"Cancelled")
        send(evaluate + b"(+ 4 5)\x01\x0b\x19\r", b"9")
        send(evaluate + b"(+ 3 6)\x1bb\x04" + b"7\r", b"10")
        send(evaluate + "你好é".encode() + b"\x7f", "你好".encode())
        send(cancel, b"cancelled")
        check(mx + b"2 dupli\t\r", "#?alpha!\n#?alpha!\n#?alpha!")
        check(undo, "#?alpha!")
        send(mx + b"describe-command\rfind-file\r", b"*Help*")
        send(b"q", b"Cancelled")
        send(b"\x08a" + b"find file\r", b"find-file")
        send(b"q", b"Cancelled")
        send(mx + b"list-command-history\r", b"Command history")
        send(b"q", b"Cancelled")
        send(mx + b"execute-extended-command\rorg-mode\r", b"Major mode: org")
        send(b"\x1bX", b"org-")
        send(cancel, b"Cancelled")
        send(evaluate + b"(commandp 'org-mode)\r", b"#t")
        send(evaluate + b"(call-interactively 'text-mode)\r", b"Major mode: text")
        send(evaluate + b"(begin (call-interactively 'duplicate) (error 'test \"cancel call\"))\r",
             b"cancel call")
        check(cancel, "#?alpha!")
    extra = """
      (import (cf extensions))
      (set-default! 'which-key-idle-delay 0)
      (define-interactive (custom-action ctx) "Custom test action" (insert! "λ"))
      (global-set-key! "C-c J j" 'custom-action)
    """
    with editor(path, "abc", extra) as (send, check):
        send(cc + b"J", b"custom-action")
        check(b"j", "λabc")
        check(mx + b"custom test action\r", "λλabc")
        check(mx + b"repeat-complex-command\r\r", "λλλabc")
        check(cx + b"h" + mx + b"upcase\r", "ΛΛΛABC")
    with editor(path, "abc") as (send, check):
        check(b"\x1b>" + mx + b"-2 forward-char\r!", "a!bc")
        send(mx + b"-100001 forward-char\r", b"Prefix argument exceeds 100000")
        check(evaluate + b"(call-interactively 'forward-char -2)\r?", "?a!bc")
        send(evaluate + b"(define-interactive (again ctx) \"Again\" (call-interactively 'again))\r",
             b"again")
        send(mx + b"again\r", b"Recursive command delegation")
print("M-x completion, history, Help, Scheme delegation and prefix hints passed")
