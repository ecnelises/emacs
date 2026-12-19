;;; cf-emacs-chez-edit.el --- Opt-in daily Scheme editing -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'cf-emacs-chez)
(require 'newcomment)

(defgroup chez-edit nil "Editing with a trusted resident Chez worker." :group 'editing)
(defcustom chez-edit-script nil
  "Absolute path of a trusted daily.ss.  Reload after changing this."
  :type '(choice (const nil) file) :risky t)
(defcustom chez-edit-line-prefix nil
  "Literal line comment prefix, or nil to use the major mode."
  :type '(choice (const nil) string))
(defvar chez-edit--worker nil)
(defvar chez-edit--busy nil)
(defconst chez-edit--commands
  '("duplicate" "goto" "select" "upper" "lower" "comment" "trim" "replace"))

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
    (user-error "Set chez-edit-script to your trusted local daily.ss"))
  (let ((chez-edit--busy t) candidate reply)
    (unwind-protect
        (progn
          (setq candidate (cf-emacs-chez-start
                           chez-edit-script (lambda (_ result) (setq reply result))))
          (while (not reply) (accept-process-output candidate 0.05))
          (unless (vectorp reply) (signal (car reply) (cdr reply)))
          (unless (seq-every-p (lambda (s) (seq-contains-p reply s #'equal))
                               chez-edit--commands)
            (user-error "Incomplete Chez editing command set"))
          (let ((inhibit-quit t))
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
  (when chez-edit--busy (user-error "Scheme command in progress"))
  (unless (process-live-p chez-edit--worker) (chez-edit-reload))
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

(defun chez-edit-duplicate (count)
  "Duplicate selection or line COUNT times, following the last copy."
  (interactive "p")
  (unless (and (integerp count) (<= 1 count 100)) (user-error "Use 1 to 100 copies"))
  (chez-edit--run "duplicate" (vector count)))

(defun chez-edit-goto-line (line)
  "Go to accessible logical LINE, starting at one."
  (interactive (list (or (and current-prefix-arg (prefix-numeric-value current-prefix-arg))
                         (read-number "Line: "))))
  (unless (and (integerp line) (> line 0)) (user-error "Expected a positive line"))
  (chez-edit--run "goto" (vector line)))

(defun chez-edit-comment ()
  "Toggle line comments over the selected lines or the current line."
  (interactive)
  (let ((prefix (or chez-edit-line-prefix
                    (and comment-start (string-blank-p (or comment-end ""))
                         (string-trim comment-start)))))
    (unless (and prefix (not (string-blank-p prefix)) (not (string-match-p "[\r\n]" prefix)))
      (user-error "Set chez-edit-line-prefix for this mode"))
    (chez-edit--run "comment" (vector prefix))))

(defun chez-edit-select-line ()
  "Select the logical line including its terminator."
  (interactive) (chez-edit--run "select"))
(defun chez-edit-upcase ()
  "Uppercase selection or current line."
  (interactive) (chez-edit--run "upper"))
(defun chez-edit-downcase ()
  "Lowercase selection or current line."
  (interactive) (chez-edit--run "lower"))
(defun chez-edit-trim ()
  "Remove trailing whitespace in the accessible buffer."
  (interactive) (chez-edit--run "trim"))

(defun chez-edit-replace (from to buffers &optional direct)
  "Review literal FROM to TO in BUFFERS.  Prefix DIRECT skips review."
  (interactive
   (let ((from (read-string "Replace literal: " nil nil
                            (when (use-region-p)
                              (buffer-substring-no-properties (region-beginning) (region-end))))))
     (list from (read-string (format "Replace %s with: " from))
           (cf-emacs-chez--read-buffers) current-prefix-arg)))
  (when (string-empty-p from) (user-error "Empty search"))
  (chez-edit--run "replace" (vector from to) buffers (not direct)))

(defvar-keymap chez-edit-mode-map
  "s-d" #'chez-edit-duplicate "s-/" #'chez-edit-comment "s-l" #'chez-edit-goto-line
  "C-c e d" #'chez-edit-duplicate "C-c e /" #'chez-edit-comment
  "C-c e g" #'chez-edit-goto-line "C-c e l" #'chez-edit-select-line
  "C-c e u" #'chez-edit-upcase "C-c e c" #'chez-edit-downcase
  "C-c e t" #'chez-edit-trim "C-c e r" #'chez-edit-replace
  "C-c e z" #'cf-emacs-workspace-undo "C-c e R" #'chez-edit-reload)

(define-minor-mode chez-edit-mode
  "Use Scheme editing shortcuts in this buffer."
  :lighter " Chez" :keymap chez-edit-mode-map)

(defun chez-edit--enable ()
  (when (derived-mode-p 'text-mode 'prog-mode) (chez-edit-mode 1)))

(define-globalized-minor-mode global-chez-edit-mode chez-edit-mode chez-edit--enable)

(provide 'cf-emacs-chez-edit)
;;; cf-emacs-chez-edit.el ends here
