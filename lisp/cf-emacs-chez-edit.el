;;; cf-emacs-chez-edit.el --- Opt-in daily Scheme editing -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'cf-emacs-chez)
(require 'newcomment)

(defgroup chez-edit nil "Editing with a trusted resident Chez worker." :group 'editing)
(defcustom chez-edit-script nil
  "Absolute path of a trusted Scheme profile.  Reload after changing this."
  :type '(choice (const nil) file) :risky t)
(defcustom chez-edit-line-prefix nil
  "Literal line comment prefix, or nil to use the major mode."
  :type '(choice (const nil) string))
(defvar chez-edit--worker nil)
(defvar chez-edit--busy nil)
(defvar chez-edit-mode-map (make-sparse-keymap))
(defvar chez-edit--installed nil)
(defvar chez-edit--defaults nil)

(defconst chez-edit--actions
  '(("group-undo" . cf-emacs-workspace-undo) ("reload" . chez-edit-reload)
    ("help" . chez-edit-help) ("open" . find-file) ("save" . save-buffer)
    ("undo" . undo-only) ("redo" . undo-redo) ("copy" . kill-ring-save)
    ("cut" . kill-region) ("paste" . yank) ("select-all" . mark-whole-buffer)
    ("buffers" . ibuffer) ("directory" . dired-jump)))
(defconst chez-edit--booleans
  '(use-dialog-box use-short-answers mouse-yank-at-point
    save-interprogram-paste-before-kill set-mark-command-repeat-pop
    inhibit-startup-screen indent-tabs-mode))

(defun chez-edit--prompt (spec)
  (pcase spec
    ("count" (prefix-numeric-value current-prefix-arg))
    (`["number" ,prompt]
     (if current-prefix-arg (prefix-numeric-value current-prefix-arg)
       (read-number prompt)))
    (`["string" ,prompt] (read-string prompt))
    (`["selection" ,prompt]
     (read-string prompt nil nil
                  (when (use-region-p)
                    (buffer-substring-no-properties (region-beginning) (region-end)))))))

(defun chez-edit--arguments (args)
  ;; Run minibuffers before command execution so nested command loops
  ;; cannot replace this-command or consume the original prefix.
  (let ((prefix current-prefix-arg) values)
    (seq-doseq (spec args)
      (pcase spec
        ("comment" nil)
        ("review"
         (push (cf-emacs-chez--read-buffers) values)
         (push prefix values))
        (_ (push (let ((current-prefix-arg prefix)) (chez-edit--prompt spec)) values))))
    (nreverse values)))

(defun chez-edit--dispatch (name args values)
  (when chez-edit--busy (user-error "Scheme command in progress"))
  (unless (process-live-p chez-edit--worker) (chez-edit-reload))
  ;; A reload during the minibuffer, or after a worker crash, may
  ;; have changed arity or made a formerly single-buffer call multi.
  (let* ((worker (cf-emacs-chez--worker chez-edit--worker))
         (specs (car (cf-emacs-chez--worker-profile worker)))
         (spec (seq-find (lambda (s) (equal (aref s 0) name)) specs)))
    (unless (and spec (equal args (aref spec 3)))
      (user-error "Scheme declaration changed; invoke the command again")))
  (let (params buffers review)
    (seq-doseq (spec args)
      (pcase spec
        ("comment"
         (let ((token (or chez-edit-line-prefix
                          (and comment-start (string-blank-p (or comment-end ""))
                               (string-trim comment-start)))))
           (unless (and token (not (string-blank-p token))
                        (not (string-match-p "[\r\n]" token)))
             (user-error "Set chez-edit-line-prefix for this mode"))
           (push token params)))
        ("review"
         (setq buffers (pop values) review (not (pop values)))
         (unless (and (vectorp buffers) (> (length buffers) 0))
           (user-error "Select participating buffers")))
        (_
         (let ((value (pop values)))
           (unless (if (or (equal spec "count") (equal (aref spec 0) "number"))
                       (natnump value) (stringp value))
             (user-error "Invalid parameter for %s" name))
           (push value params)))))
    (when values (user-error "Too many parameters for %s" name))
    (chez-edit--run name (vconcat (nreverse params)) buffers review)))

(defun chez-edit--make-command (name doc args)
  (lambda (&rest values)
    (:documentation doc)
    (interactive (chez-edit--arguments args))
    (chez-edit--dispatch name args values)))

(defun chez-edit--bind (map key symbol)
  (unless (and (stringp key) (key-valid-p key) (not (string-empty-p key))
               (let ((found (lookup-key map (kbd key)))) (or (null found) (numberp found))))
    (error "Invalid or conflicting Scheme key %S" key))
  (keymap-set map key symbol))

(defun chez-edit--prepare (profile)
  "Build an isolated keymap and validate declarations before publication."
  (unless (and (consp profile) (vectorp (cdr profile)) (= 2 (length (cdr profile)))
               (seq-every-p #'vectorp (cdr profile)))
    (error "Expected Scheme profile protocol 3"))
  (let ((map (make-sparse-keymap)) commands settings)
    (seq-doseq (entry (car profile))
      (pcase-let ((`[,name ,doc ,keys ,args] entry))
        (unless (and (stringp doc) (vectorp keys) (vectorp args))
          (error "Invalid declaration for %s" name))
        (cl-loop for arg across args for i from 0 do
                 (unless (or (member arg '("count" "comment"))
                             (and (equal arg "review") (= i (1- (length args))))
                             (and (vectorp arg) (= 2 (length arg))
                                  (member (aref arg 0) '("string" "selection" "number"))
                                  (stringp (aref arg 1))))
                   (error "Invalid argument for %s" name)))
        (let ((sym (intern (concat "chez-edit-" name))))
          (when (and (fboundp sym)
                     (not (eq (symbol-function sym) (alist-get sym chez-edit--installed))))
            (error "Scheme command collision: %s" sym))
          (push (cons sym (chez-edit--make-command name doc args)) commands)
          (seq-doseq (key keys) (chez-edit--bind map key sym)))))
    (seq-doseq (binding (aref (cdr profile) 1))
      (pcase binding
        (`[,key ,action]
         (chez-edit--bind map key (or (cdr (assoc action chez-edit--actions))
                                      (error "Unknown host action %S" action))))
        (_ (error "Invalid Scheme binding"))))
    (seq-doseq (setting (aref (cdr profile) 0))
      (pcase setting
        (`[,(and (pred stringp) name) ,value]
         (let ((sym (intern-soft name)))
           (when (assq sym settings) (error "Repeated setting %s" name))
           (unless (and sym (default-boundp sym))
             (error "Unknown setting %s" name))
           (push (cons sym
                       (cond ((and (memq sym chez-edit--booleans) (memq value '(0 1)))
                              (= value 1))
                             ((and (eq sym 'scroll-conservatively) (natnump value)) value)
                             (t (error "Invalid profile setting %s" name))))
                 settings)))
        (_ (error "Invalid Scheme setting"))))
    (list map commands settings)))

(defun chez-edit--publish (map commands settings)
  ;; Setting watchers may signal. Keep old commands and bindings until
  ;; all preferences succeed, and undo partial changes in reverse order.
  (let (before defaults done)
    (cl-labels ((change (sym value)
                  (push (cons sym (default-value sym)) before)
                  (set-default sym value)))
      (unwind-protect
          (progn
            (pcase-dolist (`(,sym ,old ,set) chez-edit--defaults)
              (when (equal (default-value sym) set) (change sym old)))
            (pcase-dolist (`(,sym . ,value) settings)
              (push (list sym (default-value sym) value) defaults)
              (change sym value))
            (setq done t))
        (unless done
          (pcase-dolist (`(,sym . ,value) before)
            (ignore-errors (set-default sym value))))))
    (pcase-dolist (`(,sym . ,fn) chez-edit--installed)
      (when (eq (symbol-function sym) fn) (fmakunbound sym)))
    (pcase-dolist (`(,sym . ,fn) commands) (fset sym fn))
    (setcdr chez-edit-mode-map (cdr map))
    (setq chez-edit--installed commands chez-edit--defaults defaults)))

(defun chez-edit-help ()
  "List live Scheme commands, keys and documentation."
  (interactive)
  (with-help-window "*Scheme commands*"
    (princ (format "Profile %s\n\n" chez-edit-script))
    (dolist (entry (reverse chez-edit--installed))
      (let ((sym (car entry)))
        (princ (format "%s  %s\n  %s\n" sym
                       (mapconcat #'key-description
                                  (where-is-internal sym chez-edit-mode-map) ", ")
                       (documentation sym)))))))

(defun chez-edit-stop ()
  "Release the shared editor worker.  The next command starts a fresh one."
  (interactive)
  (when (and chez-edit--worker (process-get chez-edit--worker 'cf-chez-worker))
    (cf-emacs-chez-stop chez-edit--worker))
  (setq chez-edit--worker nil))

(defun chez-edit-reload ()
  "Start a replacement, preserving the current worker on startup failure."
  (interactive)
  (when chez-edit--busy (user-error "Scheme command in progress"))
  (unless (and chez-edit-script (file-name-absolute-p chez-edit-script)
               (not (file-remote-p chez-edit-script)) (file-readable-p chez-edit-script))
    (user-error "Set chez-edit-script to a trusted local Scheme profile"))
  (let ((chez-edit--busy t) candidate reply)
    (unwind-protect
        (progn
          (setq candidate (cf-emacs-chez-start
                           chez-edit-script (lambda (_ result) (setq reply result))))
          (while (not reply) (accept-process-output candidate 0.05))
          (unless (vectorp reply) (signal (car reply) (cdr reply)))
          (let* ((profile (cf-emacs-chez--worker-profile (cf-emacs-chez--worker candidate)))
                 (plan (chez-edit--prepare profile))
                 (inhibit-quit t))
            (apply #'chez-edit--publish plan)
            (chez-edit-stop)
            (setq chez-edit--worker candidate candidate nil)))
      (when (and candidate (process-get candidate 'cf-chez-worker))
        (cf-emacs-chez-stop candidate)))))

(defun chez-edit--mark ()
  (when (use-region-p)
    (unless (<= (point-min) (mark) (point-max)) (user-error "Mark outside narrowing"))
    (- (mark) (point-min))))

(defun chez-edit--run (command &optional params buffers review)
  "Run COMMAND synchronously, validating the complete result before commit."
  (let* ((chez-edit--busy t)
         (origin (current-buffer))
         (cursor (point))
         (anchor (chez-edit--mark))
         (args (vconcat (vector (or anchor :null)) params))
         (result (cf-emacs-chez--invoke chez-edit--worker command
                                        (or buffers (vector origin)) args))
         (proposals (aref result 0))
         (state (aref result 1))
         (size (cf-emacs--snapshot-size (caar proposals)))
         pos mark hits)
    (unless (and (eq origin (current-buffer)) (= cursor (point))
                 (equal anchor (chez-edit--mark)))
      (user-error "Point or selection changed while waiting for Chez"))
    (pcase-dolist (`[,a ,b ,text] (cdar proposals))
      (cl-incf size (+ (- a b) (cf-emacs--replacement-length text))))
    (pcase state
      (`[] nil)
      (`[,(and (pred natnump) n)] (setq hits n))
      (`[,(and (pred natnump) p) ,m 0]
       (unless (and (<= p size) (or (equal m []) (and (natnump m) (<= m size))))
         (error "Invalid Scheme selection"))
       (setq pos p mark (and (numberp m) m)))
      (_ (error "Invalid Scheme command result")))
    (if review
        (let ((summary (cf-emacs-workspace--review
                        proposals (format "Replace %d matches" hits))))
          (if (bufferp summary) (pop-to-buffer summary) (message "No changes"))
          summary)
      (prog1 (cf-emacs-workspace--commit proposals)
        (when pos
          (goto-char (+ (point-min) pos))
          (if mark
              (progn (set-mark (+ (point-min) mark)) (setq deactivate-mark nil))
            (deactivate-mark)))
        (when hits (message "%d matches" hits))))))

(define-minor-mode chez-edit-mode
  "Use Scheme editing shortcuts in this buffer."
  :lighter " Chez" :keymap chez-edit-mode-map)

(defun chez-edit--enable ()
  (when (derived-mode-p 'text-mode 'prog-mode) (chez-edit-mode 1)))

(define-globalized-minor-mode global-chez-edit-mode chez-edit-mode chez-edit--enable)

(defun chez-edit-initialize (file)
  "Activate a trusted Scheme profile FILE without a personal Lisp init."
  (let ((chez-edit-script file)
        (cf-emacs-chez-program (or cf-emacs-chez-program (getenv "EMACS_CHEZ"))))
    (chez-edit-reload))
  (setq chez-edit-script file
        cf-emacs-chez-program (or cf-emacs-chez-program (getenv "EMACS_CHEZ")))
  (global-chez-edit-mode 1))

(defun chez-edit-unload ()
  "Remove profile commands and settings and stop the editing worker."
  (interactive)
  (when chez-edit--busy (user-error "Scheme command in progress"))
  (global-chez-edit-mode -1)
  (chez-edit-stop)
  (chez-edit--publish (make-sparse-keymap) nil nil))

(provide 'cf-emacs-chez-edit)
;;; cf-emacs-chez-edit.el ends here
