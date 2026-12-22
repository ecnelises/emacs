;; SPDX-License-Identifier: GPL-3.0-or-later
;; Look up the editor's effective bindings only after entering the source
;; mode. A cancelled key read never changes the parent document.
(library (cf org-src-keys)
  (export source-key-commands)
  (import (chezscheme) (cf interactive) (cf org-outline) (cf orderless)
          (only (cf command-reader) choose-name))
  (define prefix-key "C-c C-v ")
  (define (key-map ctx babel?)
    (define out '())
    (for-each
      (lambda (spec)
        (let ((name (vector-ref spec 0)))
          (vector-for-each
            (lambda (key)
              (cond
                ((not babel?) (set! out (cons (cons key name) out)))
                ((and (starts? key prefix-key) (starts? name "org-babel-"))
                 (set! out (cons (cons (substring key (string-length prefix-key) (string-length key)) name)
                                 out)))))
            (vector-ref spec 2))))
      (ctx 'commands))
    (if babel? out
        (append out '(("TAB" . "indent-for-tab-command") ("RET" . "newline-and-indent")
                      ("DEL" . "backward-delete-char")))))
  (define (babel-menu ctx)
    (define keys (key-map ctx #t))
    (define rows
      (filter values
        (map (lambda (row)
               (and (not (equal? (cdr row) "org-babel-describe-bindings"))
                    (cons (format "~a   ~a" (car row) (cdr row)) (cdr row)))) keys)))
    (ctx 'call (ctx 'pick "Babel bindings" (orderless-filter (list-sort (lambda (a b) (string<? (car a) (car b))) rows)))))
  (define (babel-key ctx)
    (let* ((c (ctx 'read-key "Babel key (h for bindings)"))
           (n (char->integer c))
           (key (cond ((= n 9) "TAB")
                      ((<= 1 n 26) (string-append "C-" (string (integer->char (+ n 96)))))
                      (else (string c))))
           (row (assoc key (key-map ctx #t))))
      (unless row (error 'org-src "Unbound Babel key" key))
      (cdr row)))
  (define (source-key-commands begin-edit finish valid?)
    (define (in-language ctx)
      (define continued? (begin-edit ctx))
      (ctx 'follow
        (lambda (sub)
          (define request (sub 'auxiliary))
          (define keys (key-map sub #f))
          (define (cancel fresh)
            (when (and (not continued?) (eq? request (fresh 'auxiliary))
                       (not (fresh 'dirty? (fresh 'slot))))
              (fresh 'call "org-edit-src-abort")))
          (unless (valid? request) (error 'org-src "No source editor"))
          (let ((cmd (guard (c (else (cancel sub) (raise c)))
                       (let* ((key (choose-name sub "Key in source mode" (map car keys) #t))
                              (row (assoc key keys)))
                         (unless row (error 'org-src "Unbound source key" key))
                         (cdr row)))))
            (let ((msg (guard (c (else (sub 'follow cancel) (raise c))) (sub 'call cmd))))
              (sub 'follow
                (lambda (fresh)
                  (cond
                    ((not (eq? request (fresh 'auxiliary))) msg)
                    (continued? (finish fresh 'save))
                    (else (finish fresh 'key))))))))))
    (define (in-parent ctx)
      (define request (ctx 'auxiliary))
      (define command (and (valid? request) (babel-key ctx)))
      (unless command (error 'org-src "Open a source block editor first"))
      (let-values (((slot pos) (finish ctx 'parent)))
        (ctx 'follow (lambda (fresh) (fresh 'call-in-buffer slot command pos)))))
    (list
      (session-command "org-babel-describe-bindings" "List the current Babel bindings and choose one."
                       '#("C-c C-v h") babel-menu)
      (session-command "org-babel-do-key-sequence-in-edit-buffer" "Run a key in the block's language mode."
                       '#("C-c C-v x" "C-c C-v C-x") in-language)
      (session-command "org-src-do-key-sequence-at-code-block" "Save to Org and run a Babel key at the source block."
                       '#() in-parent)))
)
