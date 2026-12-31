;; SPDX-License-Identifier: GPL-3.0-or-later
(library (cf hooks)
  (export evil-jump-hook! notify-jump file-hook! command-hook! remember-positions! install-file-hooks!
          standalone-profile? notify-file notify-command remember-positions?
          editor-options! editor-option? terminal-clipboard!
          recent-files! recent-file-limit anzu-mode! anzu-mode?
          kill-ring-limit! kill-ring-limit
          editor-display! automatic-completion! automatic-completion? focus-mode? display-options set-display-option!
          focus-unit! focus-unit install-theme! theme-writer profile-theme
          editor-formatter! editor-runner! editor-server! editor-debug-adapter!
          editor-server-alternatives! editor-server-candidates
          editor-remote-server! editor-remote-helper! editor-ssh-config! editor-tool editor-file-mode!
          editor-project! project-commands editor-format-on-save!
          editor-mode! editor-interpreter! registered-modes mode-for-file matching-mode mode-name mode-indent mode-comment current-edit-mode)
  (import (chezscheme) (cf scope) (cf budget) (cf timing) (only (cf programs) make-program-finder))

  ;; Publish a complete profile only after loading and validation succeed.
  (define-record-type registry
    (fields (mutable places?) (mutable modes) (mutable recents)
            (mutable anzu?) (mutable kills) (mutable tools) (mutable display) (mutable completion?)
            (mutable focus-unit) (mutable theme-writer) (mutable options) (mutable interpreter)))
  (define staged (make-parameter #f))
  (define (empty-registry)
    (make-registry #f '() 0 #f 1 '() '#(system #f #f "" 15 "" 15 #f) #f 'sentence #f '() #f))
  (define live (empty-registry))
  (define (standalone-profile?) (and (staged) #t))
  (define (install-file-hooks! load! . activate)
    (fresh-runtime
      (lambda ()
        (let* ((next (empty-registry)) (old live)
               (handlers (parameterize ((staged next)) (load!))))
          (guard (c (else (set! live old) (raise c)))
            (set! live next)
            (for-each (lambda (hook) (hook)) activate)
            handlers)))))

  (define-record-type mode (fields name comment indent))
  (define plain (make-mode 'text #f 0))
  (define fundamental (make-mode 'fundamental #f 0))
  (define current-edit-mode (make-parameter plain))

  ;; The command registry is built while a new profile is still staged.
  ;; Use its last declaration for each name, just as suffix matching does.
  (define (registered-modes)
    (let loop ((rules (registry-modes (or (staged) live))) (seen '()))
      (if (null? rules)
          (fold-left (lambda (modes mode)
                       (if (assq (mode-name mode) modes) modes
                           (cons (cons (mode-name mode) mode) modes)))
                     seen (list plain fundamental))
          (let* ((mode (cdar rules)) (name (mode-name mode)))
            (loop (cdr rules) (if (assq name seen) seen (cons (cons name mode) seen)))))))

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

  ;; Check the path first. A rule for an ambiguous extension can also
  ;; request a bounded sample of a document already in the workspace.
  (define (editor-file-mode! name matches? comment indent . content)
    (unless (and (symbol? name) (procedure? matches?)
                 (bitwise-bit-set? (procedure-arity-mask matches?) 1)
                 (or (null? content)
                     (and (null? (cdr content)) (procedure? (car content))
                          (bitwise-bit-set? (procedure-arity-mask (car content)) 1)))
                 (or (not comment) (and (string? comment) (> (string-length comment) 0)))
                 (fixnum? indent) (<= 0 indent 16))
      (error 'editor-file-mode! "Expected mode, path predicate, comment prefix and indent"))
    (when (staged)
      (let ((test (lambda (path sample)
                    (and (matches? path)
                         (or (null? content) (and sample ((car content) (force sample))))))))
        (registry-modes-set! (staged)
          (cons (cons test (make-mode name (and comment (string->immutable-string comment)) indent))
                (registry-modes (staged)))))))

  (define (editor-interpreter! detect)
    (unless (and (procedure? detect) (bitwise-bit-set? (procedure-arity-mask detect) 1))
      (error 'editor-interpreter! "Expected a procedure taking the interpreter line"))
    (when (staged) (registry-interpreter-set! (staged) detect)))

  ;; Like interpreter-mode-alist, a recognized #! precedes suffix rules.
  ;; Ignore unregistered results. No PATH lookup, shell or file-local eval.
  (define (script-rule text detect)
    (define n (string-length text))
    (and (>= n 3) (string=? "#!" (substring text 0 2))
         (let loop ((i 2))
           (cond ((or (= i n) (memv (string-ref text i) '(#\return #\newline)))
                  (let ((name (detect (substring text 2 i))))
                    (and name (assq name (registered-modes)))))
                 ((or (>= i 4096) (char=? #\nul (string-ref text i))) #f)
                 (else (loop (+ i 1)))))))
  (define (mode-for-file path . prefix)
    (or (apply matching-mode path prefix) plain))
  (define (matching-mode path . prefix)
    (let* ((n (string-length path))
           (sample (and (pair? prefix) (delay (string->immutable-string ((car prefix))))))
           (detect (registry-interpreter live))
           (rule (or (and sample detect (script-rule (force sample) detect))
                     (find (lambda (rule)
                         (let ((s (car rule)))
                           (if (procedure? s) (s (string->immutable-string path) sample)
                               (let ((i (- n (string-length s))))
                                 (and (>= i 0) (string-ci=? s (substring path i n)))))))
                           (registry-modes live)))))
      (and rule (cdr rule))))

  (define (editor-display! palette numbers color? font size han)
    (unless (and (memq palette '(system light dark solarized solarized-light solarized-dark))
                 (memq numbers '(code #f #t))
                 (boolean? color?) (string? font) (string? han) (fixnum? size) (<= 9 size 42))
      (error 'editor-display! "Invalid palette, gutter, syntax or font setting"))
    (when (staged)
      (runtime-set! 'theme-fallback palette)
      (registry-theme-writer-set! (staged) #f)
      (registry-display-set! (staged)
        (vector palette numbers color? (string->immutable-string font) size (string->immutable-string han) size #f))))
  (define (profile-theme) (vector-ref (registry-display (or (staged) live)) 0))
  (define (install-theme! name writer)
    (when (staged)
      (let ((next (vector-copy (registry-display (staged)))))
        (when name (vector-set! next 0 name))
        (registry-display-set! (staged) next)
        (registry-theme-writer-set! (staged) writer))))
  (define (theme-writer) (registry-theme-writer live))
  (define (focus-unit! unit)
    (unless (memq unit '(sentence paragraph line))
      (error 'focus-unit! "Expected sentence, paragraph or line"))
    (when (staged) (registry-focus-unit-set! (staged) unit)))
  (define (focus-unit) (registry-focus-unit live))
  (define (automatic-completion! enabled?)
    (unless (boolean? enabled?) (error 'completion "Expected a boolean"))
    (when (staged) (registry-completion?-set! (staged) enabled?)))
  (define (automatic-completion?) (registry-completion? live))
  (define (focus-mode?) (vector-ref (display-options) 7))
  (define (display-options) (registry-display live))
  (define (set-display-option! i value)
    (let ((next (vector-copy (display-options))))
      (vector-set! next i value)
      (registry-display-set! live next)))

  (define (tool-arguments mode argv)
    (unless (and (symbol? mode) (pair? argv)
                 (for-all (lambda (s) (and (string? s) (not (memv #\nul (string->list s))))) argv)
                 (positive? (string-length (car argv))))
      (error 'tool "Expected mode, program and optional string arguments"))
    (map string->immutable-string argv))
  (define (register-tool! kind mode value)
    (when (staged)
      (registry-tools-set! (staged)
        (cons (cons (cons kind mode) value) (registry-tools (staged))))))
  (define (tool! kind mode argv)
    (register-tool! kind mode (tool-arguments mode argv)))
  (define (editor-options! . flags)
    (unless (for-all (lambda (flag) (memq flag '(keep-selection start-workbench executable-scripts))) flags)
      (error 'editor-options! "Unknown editor option" flags))
    (when (staged) (registry-options-set! (staged) flags)))
  (define (editor-option? flag) (and (memq flag (registry-options live)) #t))
  (define (terminal-clipboard! copy paste)
    (unless (and (string? copy) (path-absolute? copy) (string? paste) (path-absolute? paste))
      (error 'terminal-clipboard! "Expected two absolute program paths"))
    (tool! 'clipboard 'tty (list copy paste)))

  (define (editor-formatter! mode . argv) (tool! 'format mode argv))
  (define (editor-runner! mode action . argv)
    (unless (memq action '(run test repl)) (error 'editor-runner! "Expected run, test or repl" action))
    (tool! action mode argv))
  ;; The SSH client reads a local, trusted file. The helper runs on
  ;; the remote POSIX host even when the editor runs on Windows.
  (define (editor-ssh-config! path)
    (unless (and (string? path) (path-absolute? path))
      (error 'editor-ssh-config! "Expected an absolute local OpenSSH configuration path"))
    (tool! 'remote 'ssh-config (list path)))
  ;; OpenSSH passes its command through a remote shell. Accept only
  ;; a literal absolute path here, never options or a command line.
  (define (editor-remote-helper! path)
    (unless (and (string? path) (> (string-length path) 1) (char=? (string-ref path 0) #\/)
                 (for-all (lambda (c) (or (char<=? #\a c #\z) (char<=? #\A c #\Z)
                                          (char<=? #\0 c #\9) (memv c '(#\/ #\. #\- #\_ #\+))))
                          (string->list path)))
      (error 'editor-remote-helper! "Expected a literal absolute path to emacs-remote"))
    (tool! 'remote 'helper (list path)))
  (define (editor-server! mode . argv) (tool! 'server mode argv))
  ;; Resolve optional servers once per language and profile. Do not
  ;; walk unrelated PATH entries on startup, reload or explicit overrides.
  (define-record-type server-choices (fields names selected))
  (define (editor-server-alternatives! mode first . rest)
    (let ((find (make-program-finder))
          (choices (map (lambda (args) (tool-arguments mode args)) (cons first rest))))
      (register-tool! 'server mode
        (make-server-choices (map car choices)
          (delay
            (exists (lambda (args)
                      (let ((file (find (car args))))
                        (and file (cons (string->immutable-string file) (cdr args)))))
                    choices))))))
  (define (editor-server-candidates mode)
    (let ((entry (assoc (cons 'server mode) (registry-tools live))))
      (and entry (server-choices? (cdr entry)) (server-choices-names (cdr entry)))))
  (define (editor-debug-adapter! mode . argv) (tool! 'debug-adapter mode argv))
  (define (editor-remote-server! mode . argv) (tool! 'remote-server mode argv))
  ;; Save-time execution must always be scoped to explicitly trusted roots.
  ;; An empty list disables the rule for a mode on this profile.
  (define (editor-format-on-save! mode . directories)
    (unless (and (symbol? mode)
                 (for-all (lambda (dir)
                            (and (string? dir) (path-absolute? dir)
                                 (not (memv #\nul (string->list dir))) (file-directory? dir)))
                          directories))
      (error 'editor-format-on-save! "Use existing absolute trusted directories"))
    (when (staged)
      (registry-tools-set! (staged)
        (cons (cons (cons 'save-format mode)
                    (map (lambda (dir)
                           (parameterize ((current-directory dir))
                             (let ((root (current-directory)))
                               (when (equal? root (path-parent root))
                                 (error 'format "Choose a specific directory"))
                               (string->immutable-string (path-build root "")))))
                         directories))
              (registry-tools (staged))))))
  (define (editor-project! marker compile test)
    (unless (and (for-all (lambda (s)
                            (and (string? s) (positive? (string-length s))
                                 (not (exists (lambda (c) (char<? c #\space)) (string->list s)))))
                          (list marker compile test))
                 (equal? marker (path-last marker)) (not (member marker '("." ".."))))
      (error 'editor-project! "Expected marker file name, compile command and test command"))
    (tool! 'build 'project (list marker compile test)))
  (define (project-commands)
    (map cdr (filter (lambda (row) (eq? (caar row) 'build)) (registry-tools live))))
  (define (editor-tool kind mode)
    (let ((key (cons kind mode)))
      (let loop ((tools (registry-tools live)))
        (cond ((null? tools) #f)
              ((not (equal? key (caar tools))) (loop (cdr tools)))
              ((server-choices? (cdar tools))
               ;; As before, failing to find any optional server leaves
               ;; an earlier rule (such as the pylsp default) in effect.
               (or (force (server-choices-selected (cdar tools))) (loop (cdr tools))))
              (else (cdar tools))))))

  (define (register! event callback arity)
    (unless (and (procedure? callback)
                 (bitwise-bit-set? (procedure-arity-mask callback) arity))
      (error 'hook (if (= arity 2) "Expected a two-argument handler"
                       "Expected a three-argument handler")))
    ;; Lazy packages load after profile staging. Keep their hooks with
    ;; the rest of the live registry, in registration order. Each closure
    ;; also owns settings and keys installed when it eventually runs.
    (let ((entry (list event (current-scope) (scope-procedure callback))))
      (runtime-set! 'editor-hooks (append (runtime-ref 'editor-hooks) (list entry)))
      (scope-track!
        (lambda () (runtime-set! 'editor-hooks (remq entry (runtime-ref 'editor-hooks)))))))

  (define (run-hooks event invoke)
    ;; A preceding callback can unload or replace the next callback's
    ;; owner. New registrations take effect on the next notification.
    (for-each
      (lambda (entry)
        (when (and (eq? event (car entry)) (scope-live? (cadr entry)))
          (parameterize ((exit-handler (lambda args (error 'hook "Cannot exit from an editor hook"))))
            (input-phase "hook")
            (run-with-budget (lambda () (invoke (caddr entry))))
            (input-phase "hooked"))))
      (runtime-ref 'editor-hooks)))

  (define (evil-jump-hook! event callback)
    (unless (memq event '(evil-jumps-pre-jump-hook evil-jumps-post-jump-hook))
      (error 'evil-jump-hook! "Unknown jump event"))
    (unless (and (procedure? callback) (bitwise-bit-set? (procedure-arity-mask callback) 0))
      (error 'evil-jump-hook! "Expected a zero-argument procedure"))
    (register! event callback 0))
  (define (notify-jump event)
    (run-hooks event (lambda (callback) (callback))))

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
    (run-hooks event
      (lambda (hook)
        (hook (string->immutable-string name) (string->immutable-string path) point))))

  (define (notify-file event path value . active)
    (let ((mode (if (pair? active) (car active) (mode-for-file path)))
          (arg (delay (if (string? value) (string->immutable-string value) value))))
      (run-hooks event
        (lambda (hook)
          (parameterize ((current-edit-mode mode))
            (hook (string->immutable-string path) (force arg))))))))
