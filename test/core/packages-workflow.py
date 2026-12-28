# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise the local package manifest and the examples shipped in the app."""
import os
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, scheme, undo


def mx(name):
    return b"\x1bx" + name.encode() + b"\r"


def evaluate(form, marker):
    send(b"\x03z:", b"Eval Scheme")
    send(form.encode() + b"\r", marker)


def value(form, expected):
    evaluate(form, b"=> " + expected.encode())


with TemporaryDirectory() as tmp:
    root = Path(tmp)
    path = root / "file.txt"
    config = """(import (cf extensions))
      (define (src name) (path-build (path-parent (car (command-line))) name))
      (register-package! 'entry "1" (src "entry.scm") '((helper "2")) '(entry-run))
      (register-package! 'helper "2" (src "helper.scm"))
      (global-set-key! "C-c j" 'entry-run)"""
    entry = root / "entry.scm"
    helper = root / "helper.scm"
    helper.write_text("""(define private "helper")
        (set-default! 'package-value private)
        (define-interactive (helper-run ctx) "Test helper" (insert! private))""")
    entry_body = """(define private "entry")
        (define-interactive (entry-run ctx) "Test entry"
          (insert! (format "~a ~a ~a" private (buffer-value 'package-value)
                           (current-prefix-argument))))"""
    key = b"\x03j"
    with editor(path, "seed", config) as (send, check):
        value("(registered-packages)", "(entry helper)")
        value("(loaded-packages)", "()")
        value("(commandp 'entry-run)", "#t")
        send(key, b"Missing package source")
        value("(loaded-extensions)", "()")
        value("(commandp 'helper-run)", "#f")
        value("(buffer-value 'package-value 'clean)", "clean")
        entry.write_text('(set-default! \'broken #t)')
        send(key, b"entry did not define entry-run")
        value("(buffer-value 'broken #f)", "#f")
        entry.write_text(entry_body)
        check(b"\x153" + key, "entry helper 3seed")
        check(undo, "seed")
        value("(loaded-packages)", "(entry helper)")
        check(mx("helper-run"), "helperseed")
        check(undo, "seed")
        evaluate("(unload-extension! 'helper)", b"Unload entry first")
        entry.write_text('(define private "changed") (error \'test "rejected replacement")')
        evaluate("(reload-package! 'entry)", b"rejected replacement")
        check(key, "entry helper #fseed")
        check(undo, "seed")
        entry.write_text(entry_body.replace('"entry"', '"new"'))
        send(mx("reload-package") + b"entry\r", b"Reload package  entry")
        check(key, "new helper #fseed")
        check(undo, "seed")
        send(mx("unload-package") + b"entry\r", b"Unload package  entry")
        value("(loaded-packages)", "(helper)")
        value("(unload-package! 'helper)", "helper")
        value("(loaded-packages)", "()")
        value("(commandp 'entry-run)", "#t")
        check(key, "new helper #fseed")
        check(undo, "seed")
        send(mx("list-packages"), b"*Packages*")
        send(b"", b"entry  1  loaded")
        send(b"nu", b"Unload entry first")
        send(b"pu", b"Unload package  entry")
        send(b"r", b"Select a loaded package")
        send(b"\r", b"Load package  entry")
        entry.write_text('(error \'test "page reload rejected")')
        send(b"r", b"page reload rejected")
        send(b"q", b"Cancelled")
        check(key, "new helper #fseed")
        check(undo, "seed")
        send(b"\x03,R", b"Reloaded Scheme profile")
        value("(loaded-packages)", "()")
    print("Lazy commands, exact dependencies, isolation, rollback and reload passed")

    hooks = """(define-interactive (entry-run ctx) "Install" "Watching edits")
        (command-hook! 'before-command
          (lambda (name path p)
            (when (equal? name "insert-text")
              (set-local! 'hits (+ 1 (buffer-value 'hits 0))))))
        (command-hook! 'after-command
          (lambda (name path p)
            (when (and (equal? name "insert-text") (= p 2))
              (error 'test "Rejected second character"))))
        (file-hook! 'before-save
          (lambda (path text)
            (set-local! 'saved (buffer-value 'hits 0))))"""
    entry.write_text(hooks)
    with editor(path, "seed", config) as (send, check):
        send(key, b"Watching edits")
        check(b"x", "xseed")
        counters = "(list (buffer-value 'hits 0) (buffer-value 'saved 0))"
        value(counters, "(1 1)")
        entry.write_text(hooks + """(error 'test "Failed after registering hooks")""")
        evaluate("(reload-package! 'entry)", b"Failed after registering hooks")
        send(b"y", b"Rejected second character")
        value(counters, "(1 1)")
        check(undo, "seed")
        entry.write_text(hooks)
        value("(reload-package! 'entry)", "entry")
        value(counters, "(0 0)")
        check(b"z", "zseed")
        value(counters, "(1 1)")
        value("(unload-package! 'entry)", "entry")
        check(b"!", "z!seed")
        value(counters, "(0 0)")
    print("Lazy command and file hooks follow package load, rollback and unload")

    provider = """(define-interactive (entry-run ctx) "Install" "Source ready")
        (define-completion-source! 'c 'dates
          (lambda (v) (list (completion-candidate 0 3 "@due-date"))))"""
    entry.write_text(provider)
    with editor(root / "dates.c", "@du", config) as (send, check):
        sources = "(completion-source-names 'c)"
        value(sources, "()")
        send(key, b"Source ready")
        value(sources, "(dates)")
        send(b"\x05\x03l\t", b"Completed")
        check(b"", "@due-date")
        check(undo, "@du")
        newer = provider.replace("@due-date", "@duration")
        entry.write_text(newer + """(error 'test "Rejected dates")""")
        evaluate("(reload-package! 'entry)", b"Rejected dates")
        check(b"\x03l\t", "@due-date")
        check(undo, "@du")
        entry.write_text(newer)
        value("(reload-package! 'entry)", "entry")
        value(sources, "(dates)")
        check(b"\x03l\t", "@duration")
        check(undo, "@du")
        value("(unload-package! 'entry)", "entry")
        value(sources, "()")
        send(b"\x03l\t", b"No matching completion")
    entry.write_text(hooks)
    print("Lazy completion provider, failed reload, successful replacement and unload passed")

    with editor(path, "seed", config) as (send, check):
        value("""(register-package! 'old "1" (src "old.scm") '((helper "1")))""", "old")
        evaluate("(load-package! 'old)", b"old requires helper 1, registered 2")
        value("""(register-package! 'a "1" (src "a.scm") '((b "1")))""", "a")
        evaluate("(load-package! 'a)", b"Unknown local package b")
        value("""(register-package! 'b "1" (src "b.scm") '((a "1")))""", "b")
        evaluate("(load-package! 'a)", b"Package dependency cycle")
        evaluate("""(register-package! 'other "1" (src "a.scm") '() '(new-command entry-run))""",
                 b"Command already registered")
        value("(commandp 'new-command)", "#f")
        evaluate("""(define-interactive (entry-run ctx) "Override" "no")""",
                 b"entry-run is reserved by package entry")
        value("(loaded-extensions)", "()")
        check(b"", "seed")
    print("Invalid graphs and conflicting registrations rejected before execution")

    for name in ("review.scm", "todo-notes.scm"):
        (root / name).write_bytes((scheme / name).read_bytes())
    config = """(import (cf extensions))
      (define here (or (getenv "REV_EXAMPLE_ROOT") (path-parent (car (command-line)))))
      (register-package! 'review "1" (path-build here "review.scm") '() '(review-unsaved))
      (register-package! 'notes "1" (path-build here "todo-notes.scm") '()
                         '(todo-notes todo-notes-mode))"""
    raw = "top 😀\r\nTODO: 写测试\r\nFIXME: later\r\n"
    with editor(path, raw, config) as (send, check):
        send(mx("todo-notes-mode"), b"todo-notes-mode on")
        send(key, b"*Code Notes*")
        send(b"", "TODO: 写测试".encode())
        send(b"nv", b"Visited note")
        a = raw.index("FIXME:")
        value("(overlays-at-point)", f"((todo-notes {a} {a + len('FIXME: later')} todo-note))")
        check(b"X", raw.replace("FIXME:", "XFIXME:"))
        value("""(define-interactive (notes-again ctx) "Reopen" (ctx 'page 'visit "*Code Notes*"))""",
              "notes-again")
        send(mx("notes-again"), b"*Code Notes*")
        send(b"v", b"Target changed")
        send(b"q", b"Cancelled")
        check(undo, raw)
        value("(unload-package! 'notes)", "notes")
        value("(overlays-at-point)", "()")
        send(mx("notes-again"), b"Page unavailable")
        send(key, b"Unbound key C-c j")
        send(b"X" + mx("review-unsaved"), b"*Unsaved*")
        send(b"v", b"Review buffer")
        check(undo, raw)
        value("(unload-package! 'review)", "review")
        send(b"\x03U", b"Unbound key C-c U")
    print("Bundled packages, asynchronous highlights, links and cleanup passed")

    # A failed reload in another project must keep both local modes,
    # annotations and the last page. A good replacement retires them.
    source = root / "todo-notes.scm"
    content = source.read_text()
    source.write_text(content + """
      (define-interactive (slow-notes ctx) "Delay one scan"
        (run-process! '("sh" "-c" "while [ ! -f ready ]; do sleep 0.02; done; echo 1")
                      "" notes-report))""")
    first, second = (root / name for name in ("project-one", "project-two"))
    for project in first, second:
        project.mkdir()
        (project / ".projectile").touch()
    a, b = first / "a.txt", second / "b.txt"
    one, two = "TODO: alpha\n", "FIXME: beta\n"
    b.write_text(two)
    projects = config + """
      (define-interactive (notes-again ctx) "Reopen" (ctx 'page 'visit "*Code Notes*"))"""
    with editor(a, one, projects, companions=[b], REV_EXAMPLE_ROOT=str(root)) as (send, check):
        toggle = mx("todo-notes-mode")

        def switch(file, project):
            send(b"\x18b" + file.name.encode() + b"\r", file.name.encode())
            value("(project-name)", '"' + project.name + '"')

        def marked(tag, label):
            value("(get-text-property 0 'todo-notes-tag)", '"' + tag + '"')
            value("(overlays-at-point)", f"((todo-notes 0 {len(label) - 1} todo-note))")

        def cleared():
            value("(get-text-property 0 'todo-notes-tag)", "#f")
            value("(overlays-at-point)", "()")
            send(key, b"Unbound key C-c j")
            send(mx("notes-again"), b"Page unavailable")

        send(toggle, b"todo-notes-mode on")
        send(mx("slow-notes"), b"Scheme process running")
        switch(b, second)
        (first / "ready").touch()
        send(b"", b"Stale result discarded. Buffer changed")
        cleared()
        switch(a, first)
        send(key, b"*Code Notes*")
        send(b"", b"TODO: alpha")
        send(b"q", b"Cancelled")
        marked("TODO:", one)
        switch(b, second)
        send(key, b"Unbound key C-c j")
        send(toggle + key, b"*Code Notes*")
        send(b"", b"FIXME: beta")
        send(b"q", b"Cancelled")
        marked("FIXME:", two)
        source.write_text(content + "\n(error 'notes \"failed project reload\")\n")
        evaluate("(reload-package! 'notes)", b"failed project reload")
        marked("FIXME:", two)
        switch(a, first)
        marked("TODO:", one)
        send(mx("notes-again"), b"*Code Notes*")
        send(b"", b"FIXME: beta")
        send(b"v", b"Visited note")
        value("(project-name)", '"project-two"')
        marked("FIXME:", two)
        source.write_text(content)
        value("(reload-package! 'notes)", "notes")
        cleared()
        switch(a, first)
        cleared()
        send(toggle + key, b"*Code Notes*")
        send(b"", b"TODO: alpha")
        send(b"q", b"Cancelled")
        marked("TODO:", one)
        switch(b, second)
        value("(unload-package! 'notes)", "notes")
        cleared()
        switch(a, first)
        cleared()
        assert a.read_text() == one and b.read_text() == two
    print("Cross-project package keys, annotations, page targets, reload and unload passed")

    previous, following = b"\x03\x1bp", b"\x03\x1bn"
    raw = "top\r\n中文😀 TODO: first\r\n    FIXME: skip\r\n🙂 TODO: last\r\n"
    with editor(path, raw, config) as (send, check):
        send(mx("todo-notes-mode"), b"todo-notes-mode on")
        send(key, b"*Code Notes*")
        send(b"q", b"Cancelled")
        send(following, b"Visited TODO:")
        value("(point)", str(raw.index("TODO:")))
        send(following, b"Visited FIXME:")
        value("(point)", str(raw.index("FIXME:")))
        # Split the middle tag and shift the last one. Navigation follows
        # intact characters and skips stale fragments in either direction.
        check(b"\x06X", raw.replace("FIXME:", "FXIXME:"))
        send(following, b"Visited TODO:")
        value("(point)", str(raw.rindex("TODO:") + 1))
        send(following, b"No next note")
        send(previous, b"Visited TODO:")
        value("(point)", str(raw.index("TODO:")))
        send(previous, b"No previous note")
        check(undo, raw)
        send(b"\x1b<" + following, b"Visited TODO:")
        send(following, b"Visited FIXME:")
        value("""(get-text-property (point) 'todo-notes-tag)""", '"FIXME:"')
        value("(unload-package! 'notes)", "notes")
        value("""(get-text-property (point) 'todo-notes-tag)""", "#f")
        send(following, b"Unbound key C-c M-n")
    raw = "a😀 TODO: note\n" * 301
    with editor(path, raw, config) as (send, check):
        send(mx("todo-notes-mode"), b"todo-notes-mode on")
        send(key, b"*Code Notes*")
        send(b"q", b"Cancelled")
        send(b"\x1b>" + previous, b"Visited TODO:")
        value("(point)", str(len("a😀 TODO: note\n") * 299 + 3))
        send(following, b"No next note")
    print("Package navigation follows 300 notes across Unicode edits and releases properties")

    # The old per-load copy of the full mutable environment retained
    # about 120 KiB in Chez per activation, even after a full collection.
    # Measure only after warmup, leaving ample room for evaluator caches.
    def retained_bytes():
        evaluate("(begin (collect (collect-maximum-generation)) (bytes-allocated))", b"=> ")
        return int(send(b"", b"\x1b[?25h").split(b"\x1b")[0])

    with editor(path, "TODO: review 😀\r\n", config) as (send, check):
        interval = 20 if os.getenv("EMACS_CHEZ_PACKAGE_STRESS") else 4
        rounds = 6 * interval
        samples = []
        for n in range(1, rounds + 1):
            send(mx("todo-notes-mode"), b"todo-notes-mode on")
            send(key, b"*Code Notes*")
            send(b"v", b"Visited note")
            value("(reload-package! 'notes)", "notes")
            value("(unload-package! 'notes)", "notes")
            value("(list (loaded-packages) (overlays-at-point) (text-properties-at 0) "
                  "(commandp 'todo-notes-visit) (commandp 'todo-notes-next))", "(() () () #f #f)")
            send(key, b"Unbound key C-c j")
            if n % interval == 0:
                samples.append(retained_bytes())
        retained = samples[-1] - samples[0]
        assert retained < 2 * 1024 * 1024, samples
        check(b"", "TODO: review 😀\r\n")
        print(f"{rounds} package scan/reload/unload cycles passed, live heap delta {retained} bytes")
        print(f"Live bytes every {interval} cycles: {samples}")
