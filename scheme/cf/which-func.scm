;; SPDX-License-Identifier: GPL-3.0-or-later
;; Locate the innermost Scheme definition or the nearest Imenu entry.
(library (cf which-func)
  (export which-function-at which-function-label which-function-commands)
  (import (chezscheme) (cf interactive)
          (only (cf imenu) imenu-locations)
          (only (cf org-outline) org-heading-depth skip-space trim-right)
          (only (cf arguments) current-prefix-argument)
          (only (cf runtime) buffer-value editor-buffer-id current-major-mode runtime-ref set-default!))

  (define (enabled? mode)
    (let ((modes (buffer-value 'which-func-modes)))
      (or (eq? modes #t) (memq mode modes))))

  ;; On the declaration line, show its name before point has reached
  ;; the identifier. For nested forms, use exact open and close events.
  (define (locate entries scopes? p start limit)
    (define n (vector-length entries))
    (define (entry i) (vector-ref entries i))
    (let loop ((a 0) (b n))
      (if (< a b)
          (let ((m (quotient (+ a b) 2)))
            (if (<= (car (entry m)) p) (loop (+ m 1) b) (loop a m)))
          (cond ((and (not scopes?) (< a n) (< (car (entry a)) limit)
                      (or (zero? a) (< (car (entry (- a 1))) start)))
                 (cdr (entry a)))
                ((positive? a) (cdr (entry (- a 1))))
                (else #f)))))

  (define (lookup mode id stamp scope request read-text syntax p line)
    (let*-values (((entries scopes?) (imenu-locations mode id stamp scope request read-text syntax))
                  ((name) (locate entries scopes? p (vector-ref line 2) (vector-ref line 3))))
      (if (and name (eq? mode 'org) (not (buffer-value 'imenu-create-index-function))
               (null? (buffer-value 'imenu-generic-expression)))
          (trim-right (substring name (skip-space name (org-heading-depth name)) (string-length name)))
          name)))

  (define (which-function-at ctx)
    (let-values (((p m) (ctx 'selection)))
      (lookup (ctx 'mode) (ctx 'buffer-id (ctx 'slot)) (ctx 'stamp) (ctx 'scope)
              'command (lambda () (ctx 'view 'visible)) #f p (ctx 'view 'line-at p))))

  ;; The status text is plain text, including when it comes from a
  ;; heading or a user-supplied Imenu provider. Never emit control bytes.
  (define (label name)
    (if (or (not name) (string=? name "")) ""
        (let* ((n (string-length name)) (s (substring name 0 (min n 64))))
          (do ((i 0 (+ i 1))) ((= i (string-length s)))
            (when (memq (char-general-category (string-ref s i)) '(Cc Zl Zp))
              (string-set! s i #\space)))
          (string-append "[" s (if (> n 64) "…]" "]")))))

  (define (which-function-label view slot p syntax where)
    (define mode (current-major-mode))
    (if (and (buffer-value 'which-function-mode)
             (let ((place (buffer-value 'which-func-display)))
               (or (eq? place 'mode-and-header) (eq? place where)))
             (enabled? mode))
        (guard (c (else ""))
          (let* ((maxout (buffer-value 'which-func-maxout))
                 (read-text (and (or (zero? maxout) (<= (view 'size) maxout))
                                 (lambda () (view 'visible)))))
            (label
              (or (lookup mode (editor-buffer-id) (view 'stamp slot) (view 'scope)
                          'display read-text syntax p (view 'line-at p))
                  (buffer-value 'which-func-unknown)))))
        ""))

  (define (which-function-commands)
    (list
      (counted-command "which-function-mode" "Toggle the current definition in the mode line globally." '#()
        (lambda (ctx)
          (let ((on? (if (current-prefix-argument) (positive? (ctx 'argument))
                         (not (cond ((assq 'which-function-mode (runtime-ref 'defaults)) => cdr)
                                    (else #f))))))
            (when (and on? (enabled? (ctx 'mode)) (buffer-value 'imenu-create-index-function))
              (which-function-at ctx))
            (set-default! 'which-function-mode on?)
            (if on? "Which Function mode on" "Which Function mode off"))))
      (session-command "which-function" "Show the current definition or heading." '#()
        (lambda (ctx)
          (let ((name (which-function-at ctx)))
            (if name (label name) "No current definition or heading")))))))
