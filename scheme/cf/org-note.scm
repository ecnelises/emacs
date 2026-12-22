;; SPDX-License-Identifier: GPL-3.0-or-later
;; A note buffer holds a pure editing plan for one captured revision. Never
;; retain an interactive context or a mutable workspace slot in the plan.
(library (cf org-note)
  (export org-note-edit org-note-commands)
  (import (chezscheme) (cf interactive) (only (cf runtime) with-buffer buffer-value))

  (define-record-type note (fields id revision prepare))
  (define (org-note-edit ctx long? prepare publish)
    (define (ask label) (ctx 'prompt label))
    (call/cc
      (lambda (return)
        (define (editor label)
          (let ((request (make-note (ctx 'buffer-id (ctx 'slot)) (ctx 'stamp) prepare)))
            (ctx 'make-auxiliary "*Org Note*" "" request
                 '(("C-c C-c" . org-store-log-note) ("C-c C-k" . org-log-note-abort))
                 #f 0)
            (return "Org note. C-c C-c finish   C-c C-k abort")))
        (let-values (((edits msg) (prepare (if (or long? (buffer-value 'org-log-note-buffer)) editor ask))))
          (publish edits msg)))))
  (define (finish ctx abort?)
    (define n (ctx 'auxiliary))
    (unless (note? n) (error 'org "No pending log note"))
    (if abort?
        (begin (ctx 'finish-auxiliary '() (note-id n) #f) "Note cancelled")
        (let ((text (ctx 'view 'visible)))
          (let-values (((edits msg)
                        (with-buffer (note-id n) 'org
                          (lambda () ((note-prepare n) (lambda (s) text))))))
            (ctx 'finish-auxiliary
                 (list (vector (note-id n) (note-revision n) (list->vector edits))) (note-id n) #f)
            msg))))
  (define (org-note-commands)
    (list
      (session-command "org-store-log-note" "Commit the pending note and state transition together." '#()
                       (lambda (ctx) (finish ctx #f)))
      (session-command "org-log-note-abort" "Discard the note without changing its source." '#()
                       (lambda (ctx) (finish ctx #t)))))
)
