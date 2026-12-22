# SPDX-License-Identifier: GPL-3.0-or-later
"""A real PTY exercises sparse trees. Optional GNU runs compare every visible line."""
from pathlib import Path
import os
from tempfile import TemporaryDirectory

from editor_pty import editor, undo
from org_upstream import mx, upstream

source = """#+STARTUP: showeverything
* A
first text
** TODO One :work:
one body
more
*** Child
child detail
** DONE Two
second text
*** TODO Three
third detail
* B
body
** More
something else
* C
** TODO Hey
deep hit
"""
dates = """#+STARTUP: showeverything
* A
** TODO One
SCHEDULED: <2024-03-11 Mon>
more
** TODO Two
DEADLINE: <2024-04-01 Mon>
body
** DONE Three
CLOSED: [2024-01-01 Mon] DEADLINE: <2024-01-01 Mon>
end
** TODO Next
SCHEDULED: <2024-04-11 Thu>
body
** TODO Hello
<2024-03-12 Tue> [2024-05-26 Sun]
more
* B
body
"""
inspect = r"""(import (cf extensions) (only (cf decorations) buffer-folds overlays-at))
(define-interactive (visible-lines ctx) "Visible line starts"
  (let* ((folds (buffer-folds ctx)) (n (vector-ref (ctx 'view 'line-at 0) 1))
         (lines (filter (lambda (i)
                  (let ((p (vector-ref (ctx 'view 'line-range (- i 1)) 0)))
                    (not (exists (lambda (r) (< (car r) p (+ 1 (cdr r)))) folds))))
               (cdr (iota n)))))
    (format "Visible ~a" lines)))
(define-interactive (where-hit ctx) "Match at point"
  (let-values (((p m) (ctx 'selection)))
    (format "Hit ~a ~a" (+ 1 (vector-ref (ctx 'view 'line-at p) 0))
       (and (assq 'org-occur (overlays-at ctx p)) #t))))"""
sparse, tags, prefix = b"\x03/", b"\x03\\", b"\x15"
local = [
    (sparse+b"t", "(org-show-todo-tree nil)", [1, 2, 4, 9, 11, 13, 17, 18]),
    (sparse+b"TDONE\r", "(org-show-todo-tree 2)", [1, 2, 9, 13, 17]),
    (sparse+b"mwork\r", '(org-match-sparse-tree nil "work")', [1, 2, 4, 7, 13, 17]),
    (tags+b"{^wor}\r", '(org-match-sparse-tree nil "{^wor}")', [1, 2, 4, 7, 13, 17]),
    (prefix+tags+b"work\r", '(org-match-sparse-tree t "work")', [1, 2, 4, 13, 17]),
    (sparse+b"pITEM\r{One}\r", '(org-match-sparse-tree nil "ITEM={One}")', [1, 2, 4, 13, 17]),
    (sparse+b"/ONE BODY\r", '(org-occur "ONE BODY")', [1, 2, 4, 5, 6, 13, 17]),
    (sparse+b"rthree\r", '(org-occur "three")', [1, 2, 9, 11, 13, 17]),
    (sparse+b"Rdeep hit\r", '(org-occur "deep hit")', [1, 2, 13, 17, 18, 19]),
    (sparse+b"/missing\r", '(org-occur "missing")', [1, 2, 13, 17]),
    (sparse+b"/one body\r"+prefix+sparse+b"/three\r",
     '(org-occur "one body") (org-occur "three" t)', [1, 2, 4, 5, 6, 9, 11, 13, 17]),
    (b"\x1b2"+mx("org-fold-hide-sublevels"), '(org-fold-hide-sublevels 2)', [1, 2, 4, 9, 13, 15, 17, 18]),
    (mx("org-overview")+b"\x0e"+mx("org-fold-show-branches"),
     '(org-cycle-overview) (forward-line 1) (org-fold-show-branches)', [1, 2, 4, 7, 9, 11, 13, 17]),
    (sparse+b"/one body\r\x1bgn\x03\x12", '(org-occur "one body") (search-forward "one body") (org-fold-reveal)',
     [1, 2, 4, 5, 6, 7, 9, 13, 17]),
]
calendar = [
    (sparse+b"b2024-04-01\r", '(org-check-before-date "2024-04-01")', [1, 2, 3, 4, 5, 9, 10, 11, 18]),
    (sparse+b"a2024-04-01\r", '(org-check-after-date "2024-04-01")', [1, 2, 6, 7, 8, 12, 13, 14, 18]),
    (sparse+b"D2024-03-11\r2024-04-01\r", '(org-check-dates-range "2024-03-11" "2024-04-01")', [1, 2, 3, 4, 5, 18]),
    (prefix+sparse+b"d", "(org-check-deadlines '(4))", [1, 2, 6, 7, 8, 18]),
    (sparse+b"cb2024-04-01\r", """(let ((org-ts-type 'all)) (org-check-before-date "2024-04-01"))""",
     [1, 2, 15, 16, 17, 18]),
    (sparse+b"cca2024-01-01\r", """(let ((org-ts-type 'scheduled)) (org-check-after-date "2024-01-01"))""",
     [1, 2, 3, 4, 5, 12, 13, 14, 18]),
    (sparse+b"cccccca2024-01-01\r", """(let ((org-ts-type 'closed)) (org-check-after-date "2024-01-01"))""",
     [1, 2, 9, 10, 11, 18]),
    (tags+b'DEADLINE<"<2024-03-04>"\r', r'(org-match-sparse-tree nil "DEADLINE<\"<2024-03-04>\"")', [1, 2, 9, 18]),
]
def visible(lines):
    return ("Visible (" + " ".join(map(str, lines)) + ")").encode()


with TemporaryDirectory() as tmp:
    root = Path(tmp)
    path = root / "compact.org"
    for raw, cases in [(source, local), (dates, calendar)]:
        if "ORG_SOURCE" in os.environ:
            forms = ""
            for _, command, lines in cases:
                forms += f"""(save-excursion (org-fold-show-all) (org-remove-occur-highlights)
                    {command}
                    (goto-char 1) (while (not (eobp))
                      (unless (invisible-p (point)) (princ (format "%d " (line-number-at-pos))))
                      (forward-line)) (terpri))"""
            result = upstream(root, raw, forms)
            for actual, (_, command, lines) in zip(result.splitlines(), cases, strict=True):
                assert list(map(int, actual.split())) == lines, (command, actual, lines)
        for keys, command, lines in cases:
            with editor(path, raw, inspect) as (send, check):
                send(keys+mx("visible-lines"), visible(lines))
                check(b"", raw)
    print(f"{len(local)+len(calendar)} sparse tree and fold projections match Org 9.8.13 fixtures")
    for eol in ["\n", "\r\n"]:
        raw = source.replace("\n", eol)
        with editor(path, raw, inspect) as (send, check):
            send(sparse+b"/body\r\x1bgn"+mx("where-hit"), b"Hit 5 #t")
            send(b"\x1bgn"+mx("where-hit"), b"Hit 14 #t")
            send(b"\x1bgp"+mx("where-hit"), b"Hit 5 #t")
            send(b"\x03\x03"+mx("where-hit"), b"Hit 5 #f")
            send(b"\x1b<"+sparse+b"/body\r\x1bgnX"+mx("where-hit"), b"Hit 5 #f")
            check(undo, raw)
        with editor(path, raw, inspect) as (send, check):
            send(sparse+b"/missing\r\x18h\x03\x18v", b"Visible text copied")
            check(b"\x1b>\x19", raw + eol.join(["#+STARTUP: showeverything", "* A", "* B", "* C", ""]))
    raw = "#+STARTUP: showeverything\n* A\n:PROPERTIES:\n:K: x\n:END:\n#+begin_example\nabc\n#+end_example\n* B\n"
    for row, name, lines in [(4, "drawer", [1, 2, 3, 6, 7, 8, 9]), (7, "block", [1, 2, 3, 4, 5, 6, 9])]:
        with editor(path, raw, inspect) as (send, check):
            toggle = mx(f"org-fold-hide-{name}-toggle")
            send(b"\x0e"*(row-1)+toggle+mx("visible-lines"), visible(lines))
            send(toggle+mx("visible-lines"), visible(range(1, 10)))
            check(b"", raw)
    with editor(path, source, inspect + "\n(set-default! 'org-fold-show-context-detail '((default . lineage)))") as (send, check):
        send(sparse+b"/one body\r"+mx("visible-lines"), visible([1, 2, 4, 5, 6, 7, 9, 13, 17]))
    raw = ("#+STARTUP: showeverything\n* A\n:PROPERTIES:\n:VISIBILITY: children\n:END:\ntext\n"
           "** Child\nbody\n*** Grand\n* B\nbody\n* C :ARCHIVE:\n** Old\narchived\n")
    with editor(path, raw, inspect) as (send, check):
        prop = mx("org-cycle-set-visibility-according-to-property")
        send(mx("org-fold-show-all")+prop+mx("visible-lines"), visible([1, 2, 3, 4, 5, 6, 7, 10, 11, 12, 13, 14]))
        send(mx("org-overview")+prop+mx("visible-lines"), visible([1, 2, 3, 4, 5, 6, 7, 10, 12]))
        send(sparse+b"/archived\r"+mx("visible-lines"), visible([1, 2, 10, 12]))
    with editor(path, raw, inspect + "\n(set-default! 'org-sparse-tree-open-archived-trees #t)") as (send, check):
        send(sparse+b"/archived\r"+mx("visible-lines"), visible([1, 2, 10, 12, 13, 14]))
    print("Sparse highlights, repeated search, context, visible copy, nested toggles and CRLF passed")
