;; SPDX-License-Identifier: GPL-3.0-or-later
;; Optional outline for the accessible part of a source buffer. Retain
;; its identity across refreshes, never a slot number or a live context.
(import (chezscheme) (cf extensions) (only (cf imenu) for-each-imenu-entry))

(define (outline view source)
  (define slot (page-location-slot view source))
  (define rows '())
  (for-each-imenu-entry view slot
    (lambda (row col point name)
      (set! rows
        (cons (page-link (format "~a:~a  ~a" row col name)
                         "imenu-list-visit" "" (page-location view slot point))
              rows))))
  (cons (page-heading (view 'buffer-name slot))
        (if (null? rows) (list (page-text "No definitions or headings in this buffer"))
            (reverse rows))))

(define-interactive (imenu-list-visit ctx) "Visit the selected definition or heading"
  (let ((loc (ctx 'page-value)))
    (ctx 'jump (page-location-slot ctx loc) (page-location-point loc))
    "Visited definition"))

(define-interactive (imenu-list-preview ctx) "Show the selected definition in a neighboring pane"
  (ctx 'page 'preview))

(define-interactive (imenu-list ctx) "Browse definitions and headings in this buffer"
  (let ((source (page-location ctx (ctx 'slot) #f)))
    (show-page! ctx "*Imenu*" (lambda (view) (outline view source))
      '((#\o . "imenu-list-preview"))
      "n/p move   o show source   RET visit   g refresh   q quit")))
