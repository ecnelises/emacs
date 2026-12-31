# SPDX-License-Identifier: GPL-3.0-or-later
"""Edit via trusted, live Scheme definitions in an isolated embedded editor."""
from itertools import permutations
from pathlib import Path
from tempfile import TemporaryDirectory

from editor_pty import editor, scheme, undo


key, switch = b"\x03j", b"\x18\x1b[C"
toggle = b"\x1bxtry-mode\r"


def evaluate(forms, marker):
    send(b"\x03z:", b"Eval Scheme")
    send(forms.replace("\n", " ").strip().encode() + b"\r", marker)


def lines(expected, forms=""):
    # Build the marker in Scheme so that echoing the expression cannot match.
    evaluate(f"""(begin {forms}
        (format "[lines=~a]" (buffer-value 'display-line-numbers)))""",
             f"[lines={expected}]".encode())


def help_page(suffix, detail, prompt=None, query=None):
    keys = b"\x08" + suffix
    if prompt:
        send(keys, prompt)
        keys = query + b"\r"
    page = send(keys, b"*Help*") + send(b"q", b"Cancelled")
    assert detail in page, (suffix, detail, page[-1000:])


with TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    source, other = root / "source.scm", root / "other.txt"
    other.write_text("other")
    binding = """(import (cf extensions))
      (define-interactive (label ctx) "Mark" (insert! "λ"))
      (mode-set-key! 'scheme "j" 'label)"""
    with editor(source, "seed", binding) as (send, check):
        send(b"\x1b:", b"Eval Scheme")
        forms = "(define step 19) ; 中文\n(+ step\n   23)\n"
        send(b"\x1b[200~" + forms.encode() + b"\x1b[201~", b"step 19")
        send(b"\r", b"=> 42")
        check(b"j", "jseed")
        check(undo, "seed")
        lines("code", "(set-local! 'bind-printable-keys #t)")
        # The first key in this single read is unbound. Each following
        # command still runs separately and has its own undo boundary.
        check(b"kjj", "kλλseed")
        check(undo, "kλseed")
        check(undo, "kseed")
        check(undo, "seed")
        check(b"\x1b[200~kjj\x1b[201~", "kjjseed")
        check(undo, "seed")
        lines("code", "(kill-local-variable! 'bind-printable-keys)")
        check(b"j", "jseed")
    with editor(source, "seed") as (send, check):
        lines("relative", """
            (define-interactive (stamp ctx) "Stamp text" (insert! "λ"))
            (local-set-key! "C-c j" 'stamp)
            (set-default! 'display-line-numbers 'absolute)
            (mode-default! 'scheme 'display-line-numbers #f)
            (set-local! 'display-line-numbers 'relative)""")
        check(key, "λseed")
        check(undo, "seed")
        check(b"\x1bxstamp\r", "λseed")
        check(undo, "seed")

        # Physical C-h k consumes the whole sequence without executing it.
        send(b"\x08k", b"Describe key")
        page = send(b"\x18\x06", b"*Help*") + send(b"q", b"Cancelled")
        assert b"find-file" in page and b"C-x C-f" in page
        send(b"\x08k\x03j", b"*Help*")
        send(b"q", b"Cancelled")
        check(b"", "seed")
        send(b"\x08k\x18\x07", b"Cancelled")
        help_page(b"m", b"scheme")
        help_page(b"k", b"stamp", b"Describe key", b"C-c j")
        help_page(b"v", b"relative", b"Describe variable", b"display-line-numbers")
        help_page(b"f", b"Stamp text", b"Describe command", b"stamp")

        # Failed evaluation must publish neither text nor settings nor key changes.
        evaluate("""(begin
            (insert! "discard")
            (local-set-key! "C-c j" #f)
            (set-local! 'display-line-numbers #f)
            (error 'test (string-append "Deliberate " "failure")))""",
                 b"Deliberate failure")
        lines("relative")
        check(key, "λseed")
        check(undo, "seed")
        # Validation happens after the last form. Even then the edit can roll back.
        evaluate("""(begin (insert! "discard")
            (local-set-key! "C-c j" 'no-such-command))""", b"Unknown command no-such-command")
        evaluate("(exit)", b"Cannot exit from an editor command")
        check(key, "λseed")
        check(undo, "seed")

        send(b"\x18\x06other.txt\r", b"Opened file")
        send(key, b"Unbound key C-c j")
        lines("absolute", """
            (define-minor-mode! 'try-mode "Try" #f)
            (minor-mode-set-key! 'try-mode "C-c j" 'stamp)""")
        send(key, b"Unbound key C-c j")
        check(toggle + key, "λother", other)
        check(undo, "other", other)
        send(toggle + key, b"Unbound key C-c j")

        # A local key shadows a major-mode key. Removing it reveals the latter.
        lines("absolute", """
            (define-interactive (ink ctx) "Mode text" (insert! "M"))
            (mode-set-key! 'scheme "C-c j" 'ink)""")
        send(key, b"Unbound key C-c j")
        # Leave try-mode active here. Switching buffers must not carry it over.
        check(toggle + key, "λother", other)
        check(undo, "other", other)
        # Redefinition updates existing bindings in the inactive buffer too.
        lines("absolute", """
            (define-interactive (stamp ctx) "Stamp again"
              (insert! "[") (insert! "λ" "]"))""")
        check(switch + key, "[λ]seed")
        check(undo, "seed")
        lines("relative")
        lines("#f", """
            (local-set-key! "C-c j" #f)
            (kill-local-variable! 'display-line-numbers)""")
        check(key, "Mseed")
        check(undo, "seed")
        check(toggle + key, "[λ]seed")
        check(undo, "seed")

        # A successful profile reload must also reset live state in other buffers.
        send(b"\x03,R", b"Reloaded Scheme profile")
        send(key, b"Unbound key C-c j")
        lines("code")
        send(switch + key, b"Unbound key C-c j")
        lines("code")
    assert source.read_text() == "seed" and other.read_text() == "other"

    # Evaluating saved source requires explicit consent. A region replaces only
    # itself, and evaluating two forms in the buffer still takes one undo step.
    forms = '(insert! "α")\n(insert! "β" "γ")'
    with editor(source, forms) as (send, check):
        send(b"\x03zB", b"Run trusted visible buffer")
        send(b"no\r", b"Cancelled")
        check(b"\x03zByes\r", "αβγ" + forms)
        check(undo, forms)
        send(b"\x01\x00\x05\x03zR", b"Run trusted selection")
        check(b"yes\r", 'α\n(insert! "β" "γ")')
        check(undo, forms)

    # Only the last datum runs, even with a quoted delimiter and comments.
    forms = '(error "ignore me")\n(+ 12 30) ; )'
    with editor(source, forms) as (send, check):
        send(b"\x1b>\x18\x05", b"Run trusted last form")
        send(b"yes\r", b"=> 42")
        evaluate("missing-value", b"missing-value is not bound")
        snippet = root / "my extension.scm"
        snippet.write_text("""(define-interactive (loaded ctx) "From file" (insert! "L"))
            (global-set-key! "C-c j" 'loaded)""")
        send(b"\x03zL", b"Load Scheme")
        send(b"my extension.scm\r", b"Run trusted Scheme")
        send(b"yes\r", b"Evaluated Scheme")
        check(key, forms + "L")
        check(undo, forms)

    # A profile can override native C-a and introduce a new Meta prefix.
    extra = """
        (import (cf extensions))
        (mode-hook! 'scheme (lambda (path) (set-local! 'display-line-numbers 'relative)))
        (define-interactive (at-start ctx) "Custom C-a" (insert! "A"))
        (define-interactive (nested ctx) "Nested command" (insert! "J"))
        (global-set-key! "C-a" 'at-start)
        (global-set-key! "M-j f" 'nested)"""
    direct, nested, reload_keys = b"\x01", b"\x1bjf", b"\x03,R"
    with editor(source, "seed", extra=extra) as (send, check):
        lines("relative")
        check(direct + nested, "AJseed")
        check(undo, "Aseed")
        check(undo, "seed")
        send(b"\x1b:", b"Eval Scheme")
        send(b'(begin (define-interactive (hot ctx) "Live command" (insert! "H")) '
             b'(local-set-key! "M-j f" \'hot) (+ 40 2))\r', b"=> 42")
        check(nested, "Hseed")
        check(undo, "seed")

        send(b"\x18\x06other.txt\r", b"Opened file")
        lines("code")
        check(direct + nested, "AJother", other)
        check(undo + undo, "other", other)
        check(switch + nested, "Hseed")
        check(undo, "seed")

        # Neither validation failure nor a late hook error may publish changes.
        profile = root / "test-init.scm"
        updated = profile.read_text().replace('(insert! "A")', '(insert! "B")').replace(
            "display-line-numbers 'relative", "display-line-numbers 'absolute")
        for broken, marker in [
            ("""(global-set-key! "C-a" 'invalid-target)""", b"Unknown command invalid-target"),
            ("""(mode-hook! 'scheme (lambda (path) (error 'test "Hook failed")))""", b"Hook failed"),
        ]:
            profile.write_text(updated + "\n" + broken + "\n")
            send(reload_keys, marker)
            lines("relative")
            check(direct + nested, "AHseed")
            check(undo + undo, "seed")

        profile.write_text(updated)
        send(reload_keys, b"Reloaded Scheme profile")
        lines("absolute")
        check(direct + nested, "BJseed")
        check(undo + undo, "seed")
        check(switch + nested, "Jother", other)
        check(undo, "other", other)
        lines("code")

    # Native typing and save hooks see the same locals as live Scheme.
    # The after hook runs before publication. Rejecting an edit restores both.
    hooks = """
        (import (cf extensions))
        (mode-hook! 'scheme (lambda (path) (set-local! 'attempts 0)))
        (command-hook! 'before-command
          (lambda (name path p)
            (when (equal? name "insert-text")
              (set-local! 'attempts (+ 1 (buffer-value 'attempts))))))
        (command-hook! 'after-command
          (lambda (name path p)
            (when (and (equal? name "insert-text") (= p 2))
              (error 'test "Rejected second char"))))
        (file-hook! 'before-save
          (lambda (path text)
            (unless (= (buffer-value 'attempts) 1) (error 'test "Lost counter"))))"""
    with editor(source, "", extra=hooks) as (send, check):
        check(b"x", "x")
        send(b"y", b"Rejected second char")
        evaluate("(buffer-value 'attempts)", b"=> 1")
        check(b"", "x")

    # Run actual child processes through the live editor's task pump. The
    # callback gets a fresh selection, mode, undo group and settings scope.
    filters = """
        (import (cf extensions))
        (define-interactive (upcase-selection ctx) "Uppercase via tr"
          (run-process! '("tr" "a-z" "A-Z") (region-string)
            (lambda (text)
              (replace-region! text)
              (insert! "!")
              (format "Filtered ~a" (current-major-mode)))))
        (define-interactive (later ctx) "Delayed insertion"
          (run-process! '("sh" "-c" "sleep 0.2; cat") "LATE"
            (lambda (text) (insert! text) "Late insertion")))
        (global-set-key! "C-c j" 'upcase-selection)
        (global-set-key! "C-c J" 'later)"""
    with editor(source, "seed🌱", extra=filters) as (send, check):
        send(b"\x18h" + key, b"Filtered scheme")
        check(b"", "SEED🌱!")
        check(undo, "seed🌱")
        send(b"\x07\x01\x03J", b"Scheme process running")
        send(b"\x06", b"Stale result discarded. Selection changed")
        send(b"\x03J", b"Scheme process running")
        send(b"\x00", b"Stale result discarded. Selection changed")
        send(b"\x07\x03J", b"Scheme process running")
        send(b"Z", b"Stale result discarded. Buffer changed")
        check(b"", "sZeed🌱")
        check(undo, "seed🌱")
        send(b"\x03J", b"Scheme process running")
        send(b"\x07", b"Cancelled Scheme process")
        send(b"\x03J", b"Scheme process running")
        send(reload_keys, b"Reloaded Scheme profile")
        send(b"\x03J", b"Scheme process running")
        send(b"\x18\x06other.txt\r", b"Opened file")
        send(b"", b"Stale result discarded. Buffer changed")
        check(b"", "other", other)
        check(switch + b"\x01", "seed🌱")

        # No side effects on validation failures. No callback on nonzero
        # exit, timeout, oversized output, or invalid UTF-8.
        start = """(run-process! '("touch" "unexpected") "" insert!)"""
        evaluate(f'(begin {start} (insert! "bad"))', b"Put edits in the process callback")
        evaluate(f'(begin {start} {start})', b"One process per command")
        evaluate(f'''(begin {start} (local-set-key! "C-c j" 'missing-filter))''',
                 b"Unknown command missing-filter")
        evaluate("""(run-process! '("sh" "-c" "echo BAD; exit 13") "" insert!)""", b"exited 13")
        evaluate("""(run-process! '("sleep" "1") "" insert! 30)""", b"Tool timed out")
        evaluate("""(run-process! '("cat") "😀" insert! 1000 3)""", b"Tool output too large")
        evaluate(r"""(run-process! '("printf" "\\377") "" insert!)""", b"Invalid UTF-8 output")
        assert not (root / "unexpected").exists()

        evaluate("""(run-process! '("cat") "discard"
                    (lambda (s) (insert! s) (set-local! 'async-state 'bad)
                      (error 'test (string-append "Filter " "rejected"))))""", b"Filter rejected")
        evaluate("""(buffer-value 'async-state 'clean)""", b"=> clean")
        check(b"", "seed🌱")
        evaluate("""(run-process! '("printf" "%s" "$HOME;*") ""
                    (lambda (s) (insert! s) (string-append "Literal " "argument")))""",
                 b"Literal argument")
        check(b"", "$HOME;*seed🌱")
        check(undo, "seed🌱")

        # Chez engine budget stops runaway loops without freezing the UI and
        # rolls back mutable top-level state.
        evaluate("(let loop () (loop))", b"Evaluation exceeded time budget")
        evaluate("(define budget-test-var 'ok)", b"Evaluated Scheme")
        evaluate("(begin (set! budget-test-var 'dirty) (let loop () (loop)))",
                 b"Evaluation exceeded time budget")
        evaluate("budget-test-var", b"=> ok")
        evaluate('''(define-interactive (hang-cmd ctx) "Infinite loop" (let loop () (loop)))''',
                 b"=> hang-cmd")
        send(b"\x1bxhang-cmd\r", b"Evaluation exceeded time budget")
        check(b"!", "!seed🌱")

        # Scoped extensions (custodians): 100 reload cycles leave no residue,
        # failed reload rolls back, and unload removes every resource.
        evaluate("(define unload-count 0)", b"Evaluated Scheme")
        evaluate("""(define (load-demo!)
                      (define-extension! 'demo-ext
                        (lambda ()
                          (define-interactive (demo-stamp ctx) "Demo stamp" (insert! "DEMO"))
                          (define-minor-mode! 'demo-minor-mode "Toggle demo" #f)
                          (minor-mode-set-key! 'demo-minor-mode "C-c j" 'demo-stamp)
                          (global-set-key! "C-c k" 'demo-stamp)
                          (mode-hook! 'text (lambda (p) (void)))
                          (define-face! 'demo-face 'warning 'underline)
                          (workbench-action! #\\u "Demo" 'demo-stamp)
                          (on-unload! (lambda () (set! unload-count (+ unload-count 1)))))))""",
                 b"Evaluated Scheme")
        evaluate("(load-demo!)", b"=> demo-ext")
        evaluate("(loaded-extensions)", b"=> (demo-ext)")
        send(b"\x03k", b"DEMO")
        check(undo, "!seed🌱")
        for _ in range(10):
            evaluate("(do ((i 0 (+ i 1))) ((= i 10)) (load-demo!))", b"Evaluated Scheme")
        evaluate("unload-count", b"=> 100")
        evaluate("(loaded-extensions)", b"=> (demo-ext)")
        evaluate("""(define-extension! 'demo-ext
                      (lambda ()
                        (define-interactive (demo-broken ctx) "Broken" (insert! "BAD"))
                        (error 'boom "broken reload")))""", b"broken reload")
        evaluate("(commandp 'demo-stamp)", b"=> #t")
        evaluate("(commandp 'demo-broken)", b"=> #f")
        send(b"\x03k", b"DEMO")
        check(undo, "!seed🌱")
        evaluate("(unload-extension! 'demo-ext)", b"=> demo-ext")
        evaluate("unload-count", b"=> 101")
        evaluate("(loaded-extensions)", b"=> ()")
        evaluate("(commandp 'demo-stamp)", b"=> #f")
        send(b"\x03k", b"Unbound key C-c k")

        # Typed model API: document, selection, view snapshot and multi-edit transaction.
        evaluate("(document-name (current-document))", b'=> "source.scm"')
        evaluate("(document-mode (current-document))", b"=> scheme")
        evaluate("(positive? (length (document-list)))", b"=> #t")
        evaluate("(string-length (view-revision (current-view)))", b"=> 64")
        evaluate("""(define-editor-command (wrap-brackets v tx) "Wrap selection in []"
                      (let ((sel (view-selection v)))
                        (when (selection-empty? sel) (error 'wrap "Select text first"))
                        (let ((a (selection-start sel)) (b (selection-end sel)))
                          (transaction-insert! tx b "]")
                          (transaction-insert! tx a "[")
                          (transaction-select! tx (+ b 2))
                          (transaction-commit! tx)
                          "Wrapped")))""", b"=> wrap-brackets")
        # Select "!seed" (5 chars at beginning) and wrap with two disjoint edits in one undo step.
        send(b"\x01\x00\x06\x06\x06\x06\x06" + b"\x1bxwrap-brackets\r", b"Wrapped")
        check(b"", "[!seed]🌱")
        check(undo, "!seed🌱")
        # Intervals are coordinates in the original document. Insertions
        # exactly at either boundary of a replacement can be added first.
        for edits in permutations(['(transaction-insert! tx 1 "[")',
                                   '(transaction-replace! tx 1 5 s)',
                                   '(transaction-insert! tx 5 "]")']):
            evaluate(f"""(let* ((tx (make-transaction (current-view))) (s (string-copy "芽😀")))
                         {' '.join(edits)}
                         (string-set! s 0 #\\x)
                         (let ((observed (transaction-edits tx)))
                           (vector-set! (car observed) 2 "leak")
                           (set-cdr! observed '()))
                         (transaction-select! tx 4 2)
                         (list (transaction-commit! tx) (transaction-committed? tx)
                               (view-selection-text (current-view))))""", '=> (3 #t "芽😀")'.encode())
            check(b"", "![芽😀]🌱")
            check(undo, "!seed🌱")
        # A second edit in the same command fails even if the first was
        # selection-only. A rejected submit is consumed but never committed.
        evaluate("""(let* ((v (current-view)) (tx (make-transaction v)))
                      (transaction-commit! (make-transaction v))
                      (transaction-insert! tx 0 "bad")
                      (let* ((first (guard (c (else (condition-message c))) (transaction-commit! tx)))
                             (ok? (transaction-committed? tx))
                             (again (guard (c (else (condition-message c))) (transaction-commit! tx))))
                        (list first ok? again)))""",
                 b'=> ("Already submitted an edit" #f "Transaction already submitted")')
        check(b"", "!seed🌱")
        # Reject overlapping edits and double commit.
        evaluate("""(let* ((v (current-view)) (tx (make-transaction v)))
                      (transaction-replace! tx 0 2 "a")
                      (transaction-replace! tx 1 3 "b"))""", b"Overlapping edit")
        evaluate("""(let ((tx (make-transaction (current-view))))
                      (transaction-insert! tx 1 "x")
                      (transaction-delete! tx 0 2))""", b"Overlapping edit")
        evaluate("""(let ((tx (make-transaction (current-view))))
                      (transaction-insert! tx 1 "x")
                      (transaction-insert! tx 1 "y"))""", b"Overlapping edit")
        evaluate(r"""(let ((tx (make-transaction (current-view))))
                      (transaction-insert! tx 1 (string #\x #\nul #\y)))""", b"without NUL")
        evaluate("""(let* ((v (current-view)) (tx (make-transaction v)))
                      (transaction-commit! tx)
                      (transaction-commit! tx))""", b"Transaction already committed")
    print("Extension processes, cancellation, revision guards and callback rollback passed")

    # A retained typed view is data. Its command's write authority expires.
    views = r"""
    (import (cf extensions))
    (define saved-view #f)
    (define restricted #f)
    (define original-id #f)
    (define-editor-command (view-change v tx) "Keep original"
      (set! saved-view v)
      (set! original-id (view-revision (current-view)))
      (transaction-replace! tx 0 3 "new\n")
      (transaction-commit! tx)
      (let ((fresh (current-view)))
        (unless (and (string=? (view-selection-text v) "old")
                     (string=? (view-string v) "old文😀\nline")
                     (string=? (view-string fresh) "new\n文😀\nline")
                     (not (string=? original-id (view-revision fresh))))
          (error 'test "View changed with the document"))
        (format "snapshot:~a/~a" (view-read v 0 3) (view-read fresh 0 3))))
    (define-interactive (view-check ctx) "Read original"
      (collect (collect-maximum-generation))
      (unless (and (string=? original-id (view-revision saved-view))
                   (string=? (document-name (view-document saved-view)) "source.scm")
                   (equal? (view-line-at saved-view 5) '#(0 2 0 6))
                   (equal? (view-line-range saved-view 1) '#(6 10))
                   (equal? (view-read saved-view 3 5) "文😀")
                   (equal? (view-selection-text saved-view) "old"))
        (error 'test "Stale line, selection or revision"))
      "Snapshot verified")
    (define-interactive (view-write ctx) "Reject stale writer"
      (let ((tx (make-transaction saved-view)))
        (transaction-insert! tx 0 "unsafe")
        (transaction-commit! tx)))
    (define-editor-command (view-limit v tx) "Keep narrow view"
      (set! restricted v) "Kept restriction")
    (define-interactive (view-async ctx) "Read in a process callback"
      (run-process! '("cat") "old"
        (lambda (text)
          (unless (and (positive? (view-scope restricted)) (equal? text (view-string restricted))
                       (guard (c (else #t)) (view-read restricted 0 4) #f))
            (error 'test "Restriction lost after widening"))
          "Asynchronous snapshot verified")))"""
    other.write_text("other")
    with editor(source, "old文😀\nline", extra=views, companions=[other]) as (send, check):
        first_three = b"\x1b<\x00" + b"\x06" * 3
        send(first_three + b"\x1bxview-change\r", b"snapshot:old/new")
        send(b"\x1bxview-check\r", b"Snapshot verified")
        check(b"", "new\n文😀\nline")
        check(undo, "old文😀\nline")
        send(b"\x1bxview-write\r", b"Stale view")
        check(b"", "old文😀\nline")
        send(b"\x07" + first_three + b"\x18nn", b"C-x n w to widen")
        send(b"\x1bxview-limit\r", b"Kept restriction")
        send(b"\x18nw\x1bxview-async\r", b"Asynchronous snapshot verified")
        send(b"\x18k", b"Buffer closed")
        send(b"\x1bxview-check\r", b"Snapshot verified")
        send(b"\x1bxview-write\r", b"Stale view")
        check(b"", "other", other)
    print("Typed views kept immutable text after edits, widening, collection and close", flush=True)

    # Exercise the exact extension shipped in the bundle with no private imports.
    (root / "review.scm").write_bytes((scheme / "review.scm").read_bytes())
    other.write_text("other")
    with editor(source, "seed") as (send, check):
        send(b"\x03zLreview.scm\r", b"Run trusted Scheme")
        send(b"yes\r", b"Evaluated Scheme")
        send(b"X\x18\x06other.txt\r", b"Opened file")
        send(b"\x03Wu", b"*Unsaved*")
        send(b"v", b"Review buffer")
        check(b"", "Xseed")
        send(b"\x03U", b"All buffers saved.")
        send(b"q", b"Cancelled")
        check(undo, "seed")

print("Live Scheme commands, help pages, scoped keymaps, rollback and reload passed")
