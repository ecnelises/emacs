;; SPDX-License-Identifier: GPL-3.0-or-later
(library (cf hooks)
  (export file-hook! command-hook! remember-positions! install-file-hooks!
          standalone-profile? notify-file notify-command remember-positions?
          recent-files! recent-file-limit anzu-mode! anzu-mode?
          kill-ring-limit! kill-ring-limit
          editor-display! display-options set-display-option!
          editor-formatter! editor-server! editor-tool
          editor-mode! mode-for-file mode-name mode-indent mode-comment current-edit-mode)
  (import (chezscheme))

  ;; Publish a complete profile only after loading and validation succeed.
  (define-record-type registry
    (fields (mutable hooks) (mutable places?) (mutable modes) (mutable recents)
            (mutable anzu?) (mutable kills) (mutable tools) (mutable display)))
  (define staged (make-parameter #f))
  (define (empty-registry) (make-registry '() #f '() 0 #f 1 '() '#(system #f #f "" 15 "")))
  (define live (empty-registry))
  (define (standalone-profile?) (and (staged) #t))
  (define (install-file-hooks! load! . activate)
    (let ((next (empty-registry)))
      (let ((handlers (parameterize ((staged next)) (load!))))
        (let ((old live))
          (guard (c (else (set! live old) (raise c)))
            (set! live next)
            (for-each (lambda (hook) (hook)) activate)
            handlers)))))

  (define-record-type mode (fields name comment indent))
  (define plain (make-mode 'text #f 0))
  (define current-edit-mode (make-parameter plain))

  (define (editor-mode! name suffixes comment indent)
    (unless (and (symbol? name) (pair? suffixes) (list? suffixes)
                 (for-all (lambda (s) (and (string? s) (> (string-length s) 0))) suffixes)
                 (or (not comment) (and (string? comment) (> (string-length comment) 0)))
                 (fixnum? indent) (<= 0 indent 16))
      (error 'editor-mode! "Expected name, suffixes, comment prefix or #f, and indent 0–16"))
    (when (staged)
      (let ((mode (make-mode name (and comment (string->immutable-string comment)) indent)))
        (for-each
          (lambda (suffix)
            (registry-modes-set! (staged)
              (cons (cons (string->immutable-string suffix) mode) (registry-modes (staged)))))
          suffixes))))

  (define (mode-for-file path)
    (let* ((n (string-length path))
           (rule (find (lambda (rule)
                         (let* ((s (car rule)) (i (- n (string-length s))))
                           (and (>= i 0) (string-ci=? s (substring path i n)))))
                       (registry-modes live))))
      (if rule (cdr rule) plain)))

  (define (editor-display! palette numbers color? font size han)
    (unless (and (memq palette '(system light dark)) (memq numbers '(code #f #t))
                 (boolean? color?) (string? font) (string? han) (fixnum? size) (<= 9 size 42))
      (error 'editor-display! "Invalid palette, gutter, syntax or font setting"))
    (when (staged)
      (registry-display-set! (staged)
        (vector palette numbers color? (string->immutable-string font) size (string->immutable-string han)))))
  (define (display-options) (registry-display live))
  (define (set-display-option! i value)
    (let ((next (vector-copy (display-options))))
      (vector-set! next i value)
      (registry-display-set! live next)))

  (define (tool! kind mode argv)
    (unless (and (symbol? mode) (pair? argv)
                 (for-all (lambda (s) (and (string? s) (not (memv #\nul (string->list s))))) argv)
                 (positive? (string-length (car argv))))
      (error 'tool "Expected mode, program and optional string arguments"))
    (when (staged)
      (registry-tools-set! (staged)
        (cons (cons (cons kind mode) (map string->immutable-string argv)) (registry-tools (staged))))))
  (define (editor-formatter! mode . argv) (tool! 'format mode argv))
  (define (editor-server! mode . argv) (tool! 'server mode argv))
  (define (editor-tool kind mode)
    (let ((entry (assoc (cons kind mode) (registry-tools live))))
      (and entry (cdr entry))))

  (define (register! event callback arity)
    (unless (and (procedure? callback)
                 (bitwise-bit-set? (procedure-arity-mask callback) arity))
      (error 'hook (if (= arity 2) "Expected a two-argument handler"
                       "Expected a three-argument handler")))
    (when (staged)
      (registry-hooks-set! (staged)
        (append (registry-hooks (staged)) (list (cons event callback))))))

  (define (file-hook! event callback)
    (unless (memq event '(visit mode-activated before-save after-save before-close))
      (error 'file-hook! "Unknown file event"))
    (register! event callback 2))

  (define (command-hook! event callback)
    (unless (memq event '(before-command after-command))
      (error 'command-hook! "Unknown command event"))
    (register! event callback 3))

  (define (remember-positions! enabled?)
    (unless (boolean? enabled?) (error 'remember-positions! "Expected a boolean"))
    (when (staged) (registry-places?-set! (staged) enabled?)))

  (define (remember-positions?) (registry-places? live))

  (define (recent-files! count)
    (unless (and (fixnum? count) (<= 0 count 1000))
      (error 'recent-files! "Expected a history length from 0 to 1000"))
    (when (staged) (registry-recents-set! (staged) count)))
  (define (recent-file-limit) (registry-recents live))
  (define (kill-ring-limit! n)
    (unless (and (fixnum? n) (<= 1 n 200))
      (error 'kill-ring-limit! "Expected a history length from 1 to 200"))
    (when (staged) (registry-kills-set! (staged) n)))
  (define (kill-ring-limit) (registry-kills live))

  (define (anzu-mode! enabled?)
    (unless (boolean? enabled?) (error 'anzu-mode! "Expected a boolean"))
    (when (staged) (registry-anzu?-set! (staged) enabled?)))
  (define (anzu-mode?) (registry-anzu? live))
  (define (notify-command event name path point)
    (for-each
      (lambda (entry)
        (when (eq? (car entry) event)
          ((cdr entry) (string->immutable-string name) (string->immutable-string path) point)))
      (registry-hooks live)))

  (define (notify-file event path value)
    (let ((arg (delay (if (string? value) (string->immutable-string value) value))))
      (for-each
        (lambda (entry)
          (when (eq? (car entry) event)
            (parameterize ((current-edit-mode (mode-for-file path)))
              ((cdr entry) (string->immutable-string path) (force arg)))))
        (registry-hooks live)))))
