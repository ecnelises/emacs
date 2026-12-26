;; SPDX-License-Identifier: GPL-3.0-or-later
;; Optional local package. M-x todo-notes or enable todo-notes-mode for
;; C-c j. Feed the accessible text to a local awk process without a shell.
(import (chezscheme) (cf extensions))

(define (notes-report ctx output)
  (let ((input (open-input-string output)) (view (current-view)) (i (ctx 'slot)))
    (let loop ((ranges '()) (rows '()))
      (let ((line (get-line input)))
        (if (eof-object? line)
            (begin
              (overlay-put-ranges! 'todo-notes ranges 'todo-note)
              (if (null? rows) "No TODO or FIXME notes"
                  (let ((links (reverse rows)))
                    (show-page! ctx "*Code Notes*" (lambda (_) links)
                      '((#\v . "todo-notes-visit")) "RET or v visit   q return   first 300 matching lines"))))
            (let* ((n (string->number line))
                   (r (view-line-range view (- n 1))) (a (vector-ref r 0))
                   (b (let trim ((b (vector-ref r 1)))
                        (if (and (> b a) (member (view-read view (- b 1) b) '("\r" "\n")))
                            (trim (- b 1)) b)))
                   (text (view-read view a (min (+ a 160) b))))
              (loop (cons (cons a b) ranges)
                    (cons (page-link (format "~a  ~a" n text) "todo-notes-visit" ""
                                     (page-location ctx i a)) rows))))))))

(define-minor-mode! 'todo-notes-mode "Toggle C-c j to list TODO and FIXME comments" #f)
(minor-mode-set-key! 'todo-notes-mode "C-c j" 'todo-notes)
(define-face! 'todo-note 'warning 'underline)

(define-interactive (todo-notes-visit ctx) "Visit a note in the scanned revision"
  (let ((loc (ctx 'page-value)))
    (ctx 'jump (page-location-slot ctx loc) (page-location-point loc))
    "Visited note"))

(define-interactive (todo-notes ctx) "Find TODO: and FIXME: lines with awk and highlight them"
  (run-process! '("awk" "n < 300 && /TODO:|FIXME:/ {++n; print NR}")
    (view-string (current-view))
    notes-report))
