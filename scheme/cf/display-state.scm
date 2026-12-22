;; SPDX-License-Identifier: GPL-3.0-or-later
(library (cf display-state)
  (export display-stamp display-state display-ranges store! container-folds initial-org-containers initial-org-folds initialize-org-display!)
  (import (chezscheme) (cf runtime) (cf org-outline) (cf org-startup)
          (only (cf org-table) org-align-tables) (only (cf tools) format-edit))

  ;; stamp, narrowing scope, newest overlay first, disjoint hidden ranges.
  (define (display-stamp id)
    (cond ((assq id (runtime-ref 'decorations)) => cdr) (else #f)))
  (define (display-state id stamp scope)
    (let ((state (display-stamp id)))
      (and state (= (vector-ref state 0) stamp) (= (vector-ref state 1) scope) state)))
  ;; A collapsed heading can cover independently collapsed drawers or
  ;; blocks. Preserve their folds even when no boundary is drawn for them.
  (define (container-folds id stamp scope)
    (let ((state (display-state id stamp scope)))
      (if state (vector-ref state 4) '())))
  (define (store! id stamp scope marks folds . saved)
    (let ((rest (remp (lambda (entry) (eq? id (car entry))) (runtime-ref 'decorations)))
          (containers (if (pair? saved) (car saved) (container-folds id stamp scope))))
      (runtime-set! 'decorations
        (if (and (null? marks) (null? folds) (null? containers)) rest
            (cons (cons id (vector stamp scope marks folds containers)) rest)))))
  (define (display-ranges id stamp scope)
    (let ((state (display-state id stamp scope)))
      (if state (values (vector-ref state 2) (vector-ref state 3)) (values '() '()))))

  (define (initial-org-folds text)
    (if (and (eq? 'showeverything (buffer-value 'org-startup-folded))
             (not (find-string text "#+" 0)))
        '()
        (file-folds (org-scan text) #f)))

  (define (initial-org-containers rows)
    (define options (org-startup-options rows))
    (define (setting group name)
      (cond ((assq group options) => cdr) (else (buffer-value name))))
    (if (eq? (setting 'visibility 'org-startup-folded) 'showeverything) '()
        (org-startup-ranges rows 'showall
          (setting 'drawers 'org-hide-drawer-startup)
          (setting 'blocks 'org-hide-block-startup) 'plain)))
  (define (file-folds rows install!)
    (define options (org-startup-options rows))
    (define (setting group name)
      (cond ((assq group options) => cdr) (else (buffer-value name))))
    (when install!
      (let ((settings (filter (lambda (item)
                                (memq (car item) '(org-startup-indented org-startup-numerated
                                                   org-hide-leading-stars org-odd-levels-only
                                                   org-link-descriptive org-pretty-entities org-tag-persistent-alist
                                                   org-beamer-mode constants-unit-system
                                                   org-startup-with-link-previews org-startup-with-latex-preview
                                                   org-display-custom-times org-startup-shrink-all-tables))) options)))
        (unless (null? settings)
          (runtime-set! 'org-file-settings
            (cons (cons (editor-buffer-id) settings) (runtime-ref 'org-file-settings)))))
      (when (cond ((assq 'align options) => cdr) (else (buffer-value 'org-startup-align-all-tables)))
        (set! rows (install! rows))))
    (org-startup-ranges rows (setting 'visibility 'org-startup-folded)
      (setting 'drawers 'org-hide-drawer-startup)
      (setting 'blocks 'org-hide-block-startup)))

  (define (initialize-org-display! id view slot text align?)
    (define (align rows)
      (if (or (not align?) (not (zero? (view 'scope slot))) (buffer-value 'buffer-read-only))
          rows
          (let ((fresh (guard (e (else text)) (org-align-tables text rows))))
            (if (equal? text fresh) rows
                (guard (e (else rows))
                  ;; As in Org, alignment modifies the live text. Keep the
                  ;; original disk revision until the user explicitly saves.
                  (view 'format-many "org-table-align"
                        (list (cons slot (vector (format-edit text fresh)))))
                  (org-scan fresh))))))
    (with-buffer id 'org
      (lambda ()
        (runtime-set! 'org-file-settings
          (remp (lambda (entry) (eq? (car entry) id)) (runtime-ref 'org-file-settings)))
        ;; A half-written drawer or block must never prevent a visit.
        (let* ((scan? (or (not (eq? 'showeverything (buffer-value 'org-startup-folded)))
                          (buffer-value 'org-startup-align-all-tables) (find-string text "#+" 0)))
               (rows (and scan? (guard (e (else #f)) (org-scan text))))
               (folds (if rows (file-folds rows align) '()))
               (stamp (view 'stamp slot)) (scope (view 'scope slot)))
          (let-values (((marks old) (display-ranges id stamp scope)))
            (store! id stamp scope marks folds
              (cond ((not rows) '())
                    ((equal? text (view 'visible slot)) (initial-org-containers rows))
                    (else (initial-org-containers (org-scan (view 'visible slot)))))))))))
)
