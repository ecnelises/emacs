# SPDX-License-Identifier: GPL-3.0-or-later
"""Properties on surviving characters, extension scopes and editor transactions."""
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, undo, redo


def evaluate(form, marker):
    send(b"\x03z:", b"Eval Scheme")
    send(form.replace("\n", " ").strip().encode() + b"\r", marker)


def value(form, expected):
    evaluate(form, b"=> " + expected.encode())


def labels(n, expected):
    value(f"(map (lambda (p) (get-text-property p 'task)) (iota {n}))", "(" + expected + ")")


with TemporaryDirectory() as tmp:
    path = Path(tmp) / "note.txt"
    seed = "a中🙂bcd"
    with editor(path, seed) as (send, check):
        value("(put-text-property! 1 4 'task 'one)", "one")
        value("(put-text-property! 2 3 'priority 90)", "90")
        value("(document-dirty? (current-document))", "#f")
        value("(text-properties-at 2)", "((task . one) (priority . 90))")
        labels(7, "#f one one one #f #f #f")
        value("""(list (next-single-property-change 0 'task)
                       (previous-single-property-change 6 'task)
                       (next-single-property-change 1 'task)
                       (previous-single-property-change 4 'task)
                       (next-single-property-change 1 'task 3)
                       (previous-single-property-change 4 'task 2)
                       (previous-single-property-change 1 'task)
                       (next-single-property-change 4 'task))""", "(1 4 4 1 3 2 #f #f)")
        evaluate("(put-text-property! 2 8 'task 'bad)", b"Outside accessible text")
        evaluate("(remove-text-property! 3 2 'task)", b"Reversed range")
        evaluate("(previous-single-property-change 3 'task 4)", b"Reversed limit")
        evaluate("(get-text-property 3 4)", b"Expected a property symbol")
        evaluate("(begin (put-text-property! 0 6 'task 'bad) (error 'test \"rollback\"))", b"rollback")
        check(b"\x06\x06X", "a中X🙂bcd")
        labels(8, "#f one #f one one #f #f #f")
        value("(get-text-property 3 'priority)", "90")
        check(undo, seed)
        labels(7, "#f one one one #f #f #f")
        check(redo, "a中X🙂bcd")
        value("(put-text-property! 2 4 'task 'two)", "two")
        labels(8, "#f one two two one #f #f #f")
        check(b"\x01\x06\x06\x04\x04", "a中bcd")
        labels(6, "#f one one #f #f #f")
        value("(next-single-property-change 1 'task)", "3")
        value("(get-text-property 2 'priority)", "#f")
        value("(remove-text-property! 2 3 'task)", "#f")
        labels(6, "#f one #f #f #f #f")
    print("Property queries, split, removal, edit tracking and rollback passed")

    with editor(path, "aaaaaa") as (send, check):
        value("(put-text-property! 0 6 'task 'base)", "base")
        value("""(define-editor-command (edges v tx) "Replace two equal-looking edges"
                   (transaction-replace! tx 0 1 "a")
                   (transaction-replace! tx 5 6 "a")
                   (transaction-commit! tx)
                   "Both edited")""", "edges")
        send(b"\x1bxedges\r", b"Both edited")
        labels(6, "#f base base base base #f")
        check(undo, "aaaaaa")
        labels(6, "#f base base base base #f")
        send(b"\x01\x06\x00\x06\x06\x06\x18nn", b"C-x n w to widen")
        labels(4, "base base base #f")
        value("(put-text-property! 0 1 'task 'local)", "local")
        evaluate("(text-properties-at 4)", b"Outside accessible text")
        send(b"\x07\x18nw", b"Widened")
        labels(6, "#f local base base base #f")
        check(b"\x01x", "xaaaaaa")
        labels(7, "#f #f local base base base #f")
    print("Disjoint repeated text and restriction-relative coordinates passed")

    with editor(path, "abc") as (send, check):
        value("(put-text-property! 0 2 'task 'user)", "user")
        for name in ("first", "second"):
            value(f"""(define-extension! '{name}
                       (lambda () (define-interactive (annotate-{name} ctx) "Annotate"
                         (put-text-property! 1 3 'task '{name}) "Annotated")))""", name)
            send(b"\x1bxannotate-" + name.encode() + b"\r", b"Annotated")
        labels(3, "user second second")
        value("(unload-extension! 'first)", "first")
        evaluate("""(define-extension! 'second (lambda ()
                      (put-text-property! 0 3 'task 'new) (error 'test "replace failed")))""",
                 b"replace failed")
        labels(3, "user second second")
        value("(unload-extension! 'second)", "second")
        labels(3, "user user #f")
        send(b"\x184c", b"note.txt<2>")
        labels(3, "#f #f #f")
        value("(put-text-property! 2 3 'task 'clone)", "clone")
        check(b"X\x18o", "Xabc")
        labels(4, "#f user user #f")
        check(undo + b"\x18o", "abc")
        labels(3, "#f #f clone")
    print("Layer ownership, failed replacement and independent indirect views passed")
