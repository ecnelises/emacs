;; SPDX-License-Identifier: GPL-3.0-or-later
;; Optional user extension. Load with M-x load-file. Try C-c U on a dirty
;; document, or open Workbench with C-c W and press u. No file is written.
(import (chezscheme) (cf extensions))

(define (review-rows view)
  (let ((dirty (filter (lambda (i) (view 'dirty? i)) (iota (view 'count)))))
    (if (null? dirty)
        (list (page-text "All buffers saved."))
        (map (lambda (i)
               (page-link (view 'buffer-path i) "review-visit"
                          (symbol->string (view 'buffer-mode i)) (page-location view i #f)))
             dirty))))

(define-interactive (review-visit ctx) "Visit the selected modified document"
  (let ((i (page-location-slot ctx (ctx 'page-value))))
    (unless (ctx 'dirty? i)
      (error 'review "Select a row in *Unsaved*"))
    (ctx 'jump i #f)
    "Review buffer"))

(define-interactive (review-unsaved ctx) "List modified documents"
  (show-page! ctx "*Unsaved*" review-rows
              '((#\v . "review-visit"))
              "RET or v visit   g refresh   q return"))

(global-set-key! "C-c U" 'review-unsaved)
(workbench-action! #\u "Unsaved" 'review-unsaved)
