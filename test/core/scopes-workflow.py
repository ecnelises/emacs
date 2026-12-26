# SPDX-License-Identifier: GPL-3.0-or-later
"""Ownership across extension commands, mode hooks, async replies and reloads."""
import os
from pathlib import Path
from tempfile import TemporaryDirectory
import time

from editor_pty import editor, undo


def evaluate(body, marker):
    send(b"\x03z:", b"Eval Scheme")
    send(body.replace("\n", " ").strip().encode() + b"\r", marker)


def value(form, expected):
    evaluate(form, b"=> " + expected.encode())


key = b"\x03j"
with TemporaryDirectory() as tmp:
    root = Path(tmp)
    current = root / "main.txt"
    other = root / "other.scm"
    other.write_text("scheme")
    with editor(current, "seed") as (send, check):
        value("""(define-extension! 'notes
                  (lambda ()
                    (set-default! 'notes-default 'from-notes)
                    (mode-default! 'scheme 'notes-style 'styled)
                    (define-minor-mode! 'notes-mode "Toggle notes" #f)
                    (define-interactive (tag-note ctx) "Mark note"
                      (overlay-put! 'note 0 2 'warning)
                      (set-local! 'notes-local 'here)
                      (local-set-key! "C-c j" 'tag-note)
                      "Marked note")
                    (mode-hook! 'scheme
                      (lambda (path)
                        (local-set-key! "C-c j" 'tag-note)
                        (set-local! 'notes-hook 'ran)))))""", "notes")
        send(b"\x1bxnotes-mode\r", b"notes-mode on")
        send(b"\x1bxtag-note\r", b"Marked note")
        value("(overlays-at-point)", "((note 0 2 warning))")
        send(b"\x18\x06other.scm\r", b"Opened file")
        value("(list (buffer-value 'notes-hook) (buffer-value 'notes-style))", "(ran styled)")
        send(key, b"Marked note")
        value("(unload-extension! 'notes)", "notes")
        for switch in (b"", b"\x18\x1b[C"):
            send(switch + key, b"Unbound key C-c j")
            value("""(list (overlays-at-point) (local-variable? 'notes-local)
                           (local-variable? 'notes-hook) (local-variable? 'notes-mode)
                           (buffer-value 'notes-default #f) (buffer-value 'notes-style #f))""",
                  "(() #f #f #f #f #f)")
        check(b"", "seed")
    print("Scoped mode activation, local keys, settings and overlays cleaned up")

    with editor(current, "seed") as (send, check):
        value("""(begin (define-interactive (base ctx) "Base" (insert! "0"))
                        (global-set-key! "C-c j" 'base)
                        (set-default! 'layer 'base)
                        (define (install name mark)
                          (define-extension! name
                            (lambda ()
                              (editor-command! 'shared "Shared" (lambda (ctx) (insert! mark)))
                              (global-set-key! "C-c j" 'shared)
                              (set-default! 'layer name))))
                        (install 'first "1") (install 'second "2"))""", "second")
        value("(unload-extension! 'first)", "first")
        value("(buffer-value 'layer)", "second")
        check(key, "2seed")
        check(undo, "seed")
        value("(unload-extension! 'second)", "second")
        value("(buffer-value 'layer)", "base")
        value("(commandp 'shared)", "#f")
        check(key, "0seed")
        check(undo, "seed")
        value("""(begin (install 'last "3")
                     (global-set-key! "C-c j" 'base) (set-default! 'layer 'manual)
                     (unload-extension! 'last))""", "last")
        value("(buffer-value 'layer)", "manual")
        check(key, "0seed")
    print("Out-of-order unload preserves newer extensions and later user overrides")

    with editor(current, "seed") as (send, check):
        value("""(define-extension! 'early
                   (lambda ()
                     (command-hook! 'before-command
                       (lambda (name path p)
                         (when (and (equal? name "insert-text") (memq 'late (loaded-extensions)))
                           (unload-extension! 'late))))))""", "early")
        value("""(define-extension! 'late
                   (lambda ()
                     (command-hook! 'before-command (lambda args (error 'test "Stale callback")))))""",
              "late")
        check(b"A", "Aseed")
        value("(loaded-extensions)", "(early)")
        value("""(define-extension! 'looping
                   (lambda ()
                     (command-hook! 'after-command (lambda args (let loop () (loop))))))""",
              "looping")
        send(b"B", b"Evaluation exceeded time budget")
        value("(unload-extension! 'looping)", "looping")
        check(b"C", "ACseed")
    print("A hook can retire a later callback, and a runaway hook cancels the edit")

    with editor(current, "seed") as (send, check):
        value("""(define (load-worker!)
                   (define-extension! 'worker
                     (lambda ()
                       (define-interactive (old-job ctx) "Slow job"
                         (run-process! '("sh" "-c" "echo $$ > worker.pid; exec sleep 10") "" insert!))
                       (define-interactive (paint ctx) "Paint"
                         (run-process! '("cat") "ok" (lambda (s)
                           (overlay-put! 'async 0 1 'success)
                           (local-set-key! "C-c j" 'paint)
                           "Painted note"))))))
                 (load-worker!)""", "worker")
        send(b"\x1bxpaint\r", b"Painted note")
        value("(overlays-at-point)", "((async 0 1 success))")
        send(b"\x1bxold-job\r", b"Scheme process running")
        pid_file = root / "worker.pid"
        for _ in range(100):
            if pid_file.exists() and pid_file.read_text().strip():
                break
            time.sleep(.01)
        pid = int(pid_file.read_text())
        evaluate("""(define-extension! 'worker (lambda () (error 'test "bad reload")))""", b"bad reload")
        os.kill(pid, 0)
        value("(load-worker!)", "worker")
        value("(overlays-at-point)", "()")
        send(key, b"Unbound key C-c j")
        for _ in range(100):
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                break
            time.sleep(.01)
        else:
            raise AssertionError("Worker survived a successful reload")
        check(b"", "seed")
    print("Async resources, failed reload and old worker retirement passed")

    log = root / "retired"
    with editor(current, "seed") as (send, check):
        value("""(define (watch!)
                   (define-extension! 'watch
                     (lambda ()
                       (define (record text)
                         (let ((out (open-output-file "retired" 'append)))
                           (display text out) (close-output-port out)))
                       (on-unload! (lambda () (record "a")))
                       (on-unload! (lambda () (record "b"))))))
                 (watch!)""", "watch")
        evaluate("""(begin (watch!) (error 'test "discard changes"))""", b"discard changes")
        assert not log.exists()
        value("(watch!)", "watch")
        assert log.read_text() == "ba"
        send(b"\x03,R", b"Reloaded Scheme profile")
        assert log.read_text() == "baba"
    print("External cleanup runs in reverse order after successful publication only")
