;; SPDX-License-Identifier: GPL-3.0-or-later
;; A named, read-only buffer rendered by Scheme in both front ends.
;; Import (cf special) and (cf interactive) in a profile and add this
;; session command to editor-commands' package list.
;;
;; (session-command "my-report" "Show active file" '#("C-c Q")
;;   (lambda (ctx)
;;     (show-page! ctx "*Report*"
;;       (lambda (view)
;;         (list (page-heading "Current file")
;;               (page-text (view 'path))
;;               (page-link "Directory" "dired-jump" "d")))
;;       '((#\d . "dired-jump")))))
;; (workbench-action! #\r "Report" 'my-report)
;;
;; Keep the renderer independent of ctx. Its argument is a fresh query
;; context on each visit and refresh. The optional fourth argument of
;; page-link or page-action is available to the command as (ctx 'page-value).
(library (cf special)
  (export show-page! page-heading page-text page-link page-action workbench-action!
          page-location page-location? page-location-slot page-location-point same-page-position?
          page-row? page-row-kind page-row-label page-row-detail
          page-row-command page-row-value)
  (import (chezscheme) (only (cf scope) scope-binding! current-scope scope-procedure))

  ;; Keep names in profile state. Commands may be declared later or
  ;; redefined live. Removing an override reveals the original shortcut.
  (define (workbench-action! key label command)
    (define name (if (symbol? command) (symbol->string command) command))
    (unless (and (char? key) (char>? key #\space)
                 (not (memv key '(#\g #\q #\b #\/ #\delete)))
                 (or (not name)
                     (and (string? label) (positive? (string-length label))
                          (string? name) (positive? (string-length name)))))
      (error 'workbench-action! "Expected a key, label and command. g, q, b and / are reserved"))
    (scope-binding! 'workbench #f key
      (and name (list key (string->immutable-string label) (string->immutable-string name)))))

  (define (show-page! ctx name renderer . options)
    (apply ctx 'page 'show name (if (current-scope) (scope-procedure renderer) renderer) options))

  ;; A link may outlive a buffer slot, or an edit may invalidate an offset.
  ;; Resolve the identity at activation, not while rendering the page.
  (define-record-type (location make-location page-location?)
    (fields id stamp scope (immutable point page-location-point)))
  (define (page-location ctx slot point)
    (unless (or (not point) (and (fixnum? point) (<= 0 point (ctx 'visible-size slot))))
      (error 'page "Invalid buffer position"))
    (make-location (ctx 'buffer-id slot) (and point (ctx 'stamp slot))
                   (and point (ctx 'scope slot)) point))
  ;; Selection may follow a freshly rendered link at the same offset.
  ;; Activation still checks the new link's exact revision.
  (define (same-page-position? a b)
    (and (page-location? a) (page-location? b)
         (eq? (location-id a) (location-id b))
         (eqv? (location-scope a) (location-scope b))
         (page-location-point a) (eqv? (page-location-point a) (page-location-point b))))
  (define (page-location-slot ctx loc)
    (unless (page-location? loc) (error 'page "Select a buffer link"))
    (let ((i (ctx 'lookup-id (location-id loc))))
      (unless i (error 'page "Target buffer was closed"))
      (when (and (page-location-point loc)
                 (or (not (= (location-stamp loc) (ctx 'stamp i)))
                     (not (= (location-scope loc) (ctx 'scope i)))))
        (error 'page "Target changed. Run the search again"))
      i))

  (define-record-type page-row
    (fields kind label detail command value))
  (define (page-heading label)
    (make-page-row 'heading (string->immutable-string label) "" #f #f))
  ;; Both native and terminal render plain text as a single span.
  (define page-text
    (case-lambda
      ((label) (make-page-row 'text (string->immutable-string label) "" #f #f))
      ((label detail) (page-text (string-append label "  " detail)))))
  (define (button kind)
    (define (make label command detail value)
      (unless (and (string? label) (positive? (string-length label))
                   (string? command) (positive? (string-length command))
                   (string? detail)
                   (or (not value) (string? value) (fixnum? value) (page-location? value)))
        (error 'page "Expected a label, command, optional detail and text, integer or location value"))
      (make-page-row kind (string->immutable-string label) (string->immutable-string detail)
                     (string->immutable-string command)
                     (if (string? value) (string->immutable-string value) value)))
    (case-lambda
      ((label command) (make label command "" #f))
      ((label command detail) (make label command detail #f))
      ((label command detail value) (make label command detail value))))
  (define page-link (button 'link))
  (define page-action (button 'action)))
