;; SPDX-License-Identifier: GPL-3.0-or-later
;; Optional local package. M-x todo-notes or enable todo-notes-mode for
;; C-c j. Keep the package usable without a Unix toolchain on PATH.
(import (chezscheme) (cf extensions)
        (only (cf development) resolve-program)
        (only (cf buffer-regexp) for-each-regexp-match))

;; Produce the same one-based lines as the asynchronous scanner, even
;; for repeated tags on one line or a narrowed document.
(define (note-lines view)
  (let ((out (open-output-string)) (previous #f) (count 0))
    (call/1cc
      (lambda (stop)
        (for-each-regexp-match "TODO:\\|FIXME:" (view-string view) 0
          (lambda (a b)
            (let ((line (vector-ref (view-line-at view a) 0)))
              (unless (eqv? line previous)
                (set! previous line)
                (fprintf out "~a\n" (+ 1 line))
                (set! count (+ 1 count))
                (when (= count 300) (stop #t))))))))
    (get-output-string out)))

;; awk returns a line number. Locate the tag in Scheme so an awk using
;; byte columns never misplaces a note following non-ASCII text.
(define (mark-note! view a b)
  (let ((line (view-read view a b)))
    (let find ((p 0))
      (when (<= (+ p 5) (string-length line))
        (let ((tag (case (string-ref line p)
                     ((#\T) "TODO:") ((#\F) "FIXME:") (else #f))))
          (if (and tag (<= (+ p (string-length tag)) (string-length line))
                   (string=? tag (substring line p (+ p (string-length tag)))))
              (put-text-property! (+ a p) (+ a p (string-length tag)) 'todo-notes-tag tag)
              (find (+ p 1))))))))

(define (notes-report ctx output)
  (let ((input (open-input-string output)) (view (current-view)) (i (ctx 'slot)))
    (remove-text-property! 0 (view-size view) 'todo-notes-tag)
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
              (mark-note! view a b)
              (loop (cons (cons a b) ranges)
                    (cons (page-link (format "~a  ~a" n text) "todo-notes-visit" ""
                                     (page-location ctx i a)) rows))))))))

(define (visit-adjacent ctx forward?)
  (define step (if forward? next-single-property-change previous-single-property-change))
  (define view (current-view))
  (define size (view-size view))
  (let loop ((pos (point)))
    (let* ((at (step pos 'todo-notes-tag)) (tag (and at (get-text-property at 'todo-notes-tag))))
      (cond ((not at) (if forward? "No next note. C-c j to rescan" "No previous note. C-c j to rescan"))
            ;; Editing a tag can leave a property on a surviving fragment.
            ;; Visit it only if the entire original token still exists.
            ((and (member tag '("TODO:" "FIXME:"))
                  (<= (+ at (string-length tag)) (next-single-property-change at 'todo-notes-tag size))
                  (string=? tag (view-read view at (+ at (string-length tag)))))
             (ctx 'jump (ctx 'slot) at)
             (string-append "Visited " tag))
            (else (loop at))))))

(define-minor-mode! 'todo-notes-mode "Toggle C-c j to scan notes and C-c M-n / M-p to visit them" #f)
(minor-mode-set-key! 'todo-notes-mode "C-c j" 'todo-notes)
(minor-mode-set-key! 'todo-notes-mode "C-c M-n" 'todo-notes-next)
(minor-mode-set-key! 'todo-notes-mode "C-c M-p" 'todo-notes-previous)
(define-face! 'todo-note 'warning 'underline)

(define-interactive (todo-notes-next ctx) "Visit the next intact note tag from the last scan"
  (visit-adjacent ctx #t))
(define-interactive (todo-notes-previous ctx) "Visit the preceding intact note tag from the last scan"
  (visit-adjacent ctx #f))

(define-interactive (todo-notes-visit ctx) "Visit a note in the scanned revision"
  (let ((loc (ctx 'page-value)))
    (ctx 'jump (page-location-slot ctx loc) (page-location-point loc))
    "Visited note"))

(define-interactive (todo-notes ctx) "Find TODO: and FIXME: lines and highlight them"
  (let ((awk (resolve-program "awk")))
    (if awk
        (run-process! (list awk "n < 300 && /TODO:|FIXME:/ {++n; print NR}")
          (view-string (current-view)) notes-report)
        (notes-report ctx (note-lines (current-view))))))
