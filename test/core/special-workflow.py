# SPDX-License-Identifier: GPL-3.0-or-later
"""Profile-defined read-only buffers, live queries and guarded commands."""
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import cancel, editor, scheme


fixture = r"""
(import (cf interactive) (cf special))
(define renders 0)
(define previous #f)
(define (report view)
  (when previous
    (unless (guard (e (else #t)) (previous 'path) #f)
      (error 'test "Stale context still active")))
  (set! previous view)
  (set! renders (+ 1 renders))
  (list (page-heading (format "Report version ~a" renders))
        (page-text (view 'view 'visible))
        (page-action "First" "report-select" "" 1)
        (page-link "Second" "report-select" "RET to select" 2)))
(define extra
  (list
    (session-command "report" "Open report" '#("C-c Q")
      (lambda (ctx)
        (show-page! ctx "*Live Report*" report
          '((#\i . "report-select") (#\e . "report-edit") (#\a . "report-call")
            (#\r . "broken-report") (#\u . "report-undo") (#\d . "dired-jump")
            (#\x . "invalid-link") (#\v . "report-visit")))))
    (session-command "report-select" "Describe selection" '#()
      (lambda (ctx) (format "Selected row ~a" (ctx 'page-value))))
    (session-command "report-edit" "Try hidden edits" '#()
      (lambda (ctx) (ctx 'apply '#(#(0 0 "bad")) 0 #f)))
    (session-command "report-call" "Try hidden dispatch" '#()
      (lambda (ctx) (ctx 'call "duplicate")))
    (session-command "report-undo" "Try forwarding a UI signal" '#()
      (lambda (ctx) 'undo))
    (session-command "report-raw" "Try internal page dispatch" '#("C-c J")
      (lambda (ctx) (ctx 'page 'key 0)))
    (session-command "invalid-link" "Try direct editing command" '#()
      (lambda (ctx)
        (show-page! ctx "*Bad*" (lambda (view) (list (page-link "Edit" "duplicate"))))))
    (session-command "report-visit" "Revisit by name" '#()
      (lambda (ctx) (ctx 'page 'visit "*Live Report*")))
    (session-command "long-report" "Text-only page" '#("C-c Y")
      (lambda (ctx)
        (show-page! ctx "*Long Report*"
          (lambda (view)
            (map (lambda (n) (page-text (format "Text row ~a" n))) (iota 60))))))
    (session-command "broken-report" "Try replacing report" '#()
      (lambda (ctx)
        (show-page! ctx "*Live Report*"
          (lambda (view) (view 'apply '#(#(0 0 "bad")) 0 #f)))))
    (session-command "report-count" "Is the report retained?" '#("C-c Z")
      (lambda (ctx)
        (if (assoc "*Live Report*" (ctx 'page-list)) "Report retained" "Report gone")))))
"""

with TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    source, profile = root / "origin.txt", root / "init.scm"
    init = (scheme / "init.scm").read_text()
    init = init.replace("(profile-serve", fixture + "\n(profile-serve")
    init = init.replace("(append (org-commands)", "(append extra (org-commands)")
    init = init.replace("(consult-commands)", '(bind-command (consult-commands) "consult-buffer" "C-x b")')
    profile.write_text(init)
    with editor(source, "original", CHEZ_EDITOR_PROFILE=str(profile)) as (send, check):
        send(b"\x03J", b"Unknown page request")
        send(b"kept \x03Q", b"Report version 1")
        send(b"", b"kept original")
        send(b"n\r", b"Selected row 2")
        send(b"g", b"Report version 2")
        send(b"i", b"Selected row 2")
        send(b"e", b"Read-only page action")
        send(b"r", b"Read-only page renderer")
        send(b"x", b"Expected a registered session command")
        send(b"a", b"Read-only page action")
        send(b"ug", b"Report version 3")
        send(b"\r", b"Selected row 2")
        send(b"q", b"Cancelled")
        send(b"\x03Z", b"Report retained")
        send(b"\x18bLive Report\r", b"Report version 4")
        send(b"\r", b"Selected row 2")
        send(b"d", b"Dired")
        send(b"q", b"Previous buffer")
        send(b"\x18bLive Report\r", b"Report version 5")
        send(b"\x18k\x03Z", b"Report gone")
        send(b"\x03Q", b"Report version 6")
        send(b"v", b"Report version 7")
        # Failure leaves the old renderer, bindings and selected page alive.
        profile.write_text('(error \'test "Broken reload")')
        send(b"\x03,R", b"Broken reload")
        send(b"g", b"Report version 8")
        profile.write_text(init)
        send(b"\x03,R", b"Reloaded Scheme profile")
        send(b"\x03Z", b"Report gone")
        send(b"\x03Y", b"Text row 0")
        send(b"\x05", b"Text row 59")
        send(b"\x01", b"Text row 0")
        send(b"\r", b"No action here")
        send(b"q", b"Cancelled")
        check(b"", "kept original")

    custom = r"""
(workbench-action! #\r "Live report" 'report)
(workbench-action! #\f "Alternate" "report")
(workbench-action! #\e "Try edit" 'report-edit)
(workbench-action! #\d "Temporary" 'report)
(workbench-action! #\d "Temporary" #f)
(workbench-action! #\s "Invalid" 'duplicate)
"""
    profile.write_text(init + custom)
    with editor(source, "original", CHEZ_EDITOR_PROFILE=str(profile)) as (send, check):
        send(b"kept \x03W", b"Live report")
        send(b"", b"Alternate")
        # The first selectable link, the custom shortcut and the override
        # all run the same command against the current dirty document.
        send(b"\r", b"Report version 1")
        send(b"", b"kept original")
        send(b"\x1bxfind-file\r", b"Find file: ")
        send(cancel, b"Cancelled")
        send(b"q\x03Wr", b"Report version 2")
        send(b"q\x03Wf", b"Report version 3")
        send(b"q\x03We", b"Read-only page action")
        send(b"d", b"Dired: ")
        send(cancel, b"Cancelled")
        # Failed reload must leave the previous shortcut in effect.
        profile.write_text(init + r"""(workbench-action! #\q "Reserved" 'report)""")
        send(b"q\x03,R", b"are reserved")
        send(b"\x03Wr", b"Report version 4")
        profile.write_text(init)
        send(b"\x03,R", b"Reloaded Scheme profile")
        send(b"\x03Wr", b"Workbench is read-only")
        send(b"f", b"Find file: ")
        send(cancel, b"Cancelled")
        check(b"q", "kept original")

print("Live pages, Workbench customization, restricted actions, refresh and disposal passed")
