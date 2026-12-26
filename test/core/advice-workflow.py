# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise command composition across live evaluation and lazy package loads."""
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, undo


def evaluate(form, marker):
    send(b"\x03z:", b"Eval Scheme")
    send(form.replace("\n", " ").strip().encode() + b"\r", marker)


def value(form, expected):
    evaluate(form, b"=> " + expected.encode())


key = b"\x03j"
base = """(import (cf extensions))
  (define-interactive (stamp ctx) "Insert a label"
    (insert! "标") (set-local! 'from-original #t) "Stamped")
  (global-set-key! "C-c j" 'stamp)"""
with TemporaryDirectory() as tmp:
    path = Path(tmp) / "main.txt"
    with editor(path, "seed", base) as (send, check):
        value("""(define-extension! 'brackets
                   (lambda ()
                     (advice-add! 'stamp 'before 'open (lambda (ctx) (insert! "[")))
                     (advice-add! 'stamp 'after 'close (lambda (ctx) (insert! "]")))))""",
              "brackets")
        value("""(define-extension! 'wrap
                   (lambda ()
                     (advice-add! 'stamp 'around 'angle
                       (lambda (next ctx)
                         (set-local! 'from-wrapper #t)
                         (insert! (format "<~a" (current-prefix-argument)))
                         (let ((answer (next))) (insert! ">") answer)))))""", "wrap")
        value("(advice-list 'stamp)", "((angle around wrap) (close after brackets) (open before brackets))")
        send(b"\x153" + key, b"Stamped")
        check(b"", "<3[标]>seed")
        check(undo, "seed")
        send(b"\x08f", b"Describe command")
        page = send(b"stamp\r", b"*Help*") + send(b"q", b"Cancelled")
        assert b"around angle" in page and b"[wrap]" in page and b"before open" in page
        value("(unload-extension! 'wrap)", "wrap")
        value("(list (buffer-value 'from-wrapper #f) (buffer-value 'from-original #f))", "(#f #t)")
        value("""(define-interactive (stamp ctx) "Changed" (insert! "B"))""", "stamp")
        check(key, "[B]seed")
        check(undo, "seed")
        value("""(define-extension! 'override
                   (lambda () (advice-add! 'stamp 'before 'open (lambda (ctx) (insert! "!")))))""",
              "override")
        evaluate("""(define-extension! 'override
                      (lambda () (advice-add! 'stamp 'before 'open (lambda (ctx) (insert! "?")))
                        (error 'test "Discard new wrapper")))""", b"Discard new wrapper")
        check(key, "!B]seed")
        check(undo, "seed")
        value("(unload-extension! 'brackets)", "brackets")
        check(key, "!Bseed")
        check(undo, "seed")
        value("(unload-extension! 'override)", "override")
        value("(advice-list 'stamp)", "()")
        check(key, "Bseed")
    print("Advice order, help, prefix, command replacement and independent owners passed")

    with editor(path, "seed", base) as (send, check):
        evaluate("(advice-add! 'forward-char 'before 'oops values)", b"registered Scheme extension command")
        evaluate("(advice-add! 'stamp 'around 'oops (lambda (ctx) #f))", b"Expected (next ctx)")
        value("""(advice-add! 'stamp 'after 'reject
                   (lambda (ctx) (insert! "x") (error 'test "Rejected stamp")))""", "reject")
        send(key, b"Rejected stamp")
        value("(buffer-value 'from-original #f)", "#f")
        value("(advice-remove! 'stamp 'reject)", "#t")
        value("(advice-remove! 'stamp 'reject)", "#f")
        value("""(advice-add! 'stamp 'around 'double (lambda (next ctx) (next) (next)))""", "double")
        send(key, b"Advice may call next only once")
        value("(advice-member? 'stamp 'double)", "#t")
        value("""(begin (define saved #f)
                   (advice-add! 'stamp 'around 'double
                     (lambda (next ctx) (set! saved next) "Suppressed")))""", "double")
        send(key, b"Suppressed")
        evaluate("(saved)", b"Expired advice continuation")
        check(b"", "seed")
        value("""(begin
                   (define-interactive (stamp ctx) "Fail" (insert! "x") (error 'test "Broken"))
                   (advice-add! 'stamp 'around 'double
                     (lambda (next ctx) (guard (c (else "ignored")) (next)))))""", "double")
        send(key, b"Advised command failed")
        send(b"\x03,R", b"Reloaded Scheme profile")
        value("(advice-list 'stamp)", "()")
        check(key, "标seed")
    print("Advice errors, veto, duplicate and expired next, reload and rollback passed")

    package = Path(tmp) / "labels.scm"
    package.write_text("""(define-interactive (label ctx) "Label" (insert! "L"))""")
    config = """(import (cf extensions))
      (register-package! 'labels "1" (path-build (path-parent (car (command-line))) "labels.scm") '() '(label))
      (advice-add! 'label 'before 'tag (lambda (ctx) (insert! "#")))
      (define-interactive (delegate ctx) "Delegate" (call-interactively 'label))
      (global-set-key! "C-c j" 'delegate)"""
    with editor(path, "seed", config) as (send, check):
        value("(loaded-packages)", "()")
        check(key, "#Lseed")
        check(undo, "seed")
        value("(unload-package! 'labels)", "labels")
        package.write_text("""(define-interactive (label ctx) "New" (insert! "N"))""")
        check(b"\x1bxlabel\r", "#Nseed")
    print("Advice ran once across delegation and lazy package replacement")
