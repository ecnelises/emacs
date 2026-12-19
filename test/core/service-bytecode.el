;;; service-bytecode.el --- Verify the development load path -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'ert)
(require 'loadhist)
(require 'find-func)

(defconst core-service-bytecode-root
  (expand-file-name "../../lisp/" (file-name-directory load-file-name)))

(defun core-check-service-bytecode ()
  "Check that ordinary feature loading finds the outputs built by CMake."
  (let* ((outputs (prog1 command-line-args-left (setq command-line-args-left nil)))
         (dir (file-name-directory (car outputs))))
    (should-not (featurep 'term/xterm))
    (dolist (driver '(xterm fbterm konsole rxvt screen st tmux))
      (let ((path (format "term/%s.el" driver)))
        (should (member (expand-file-name (concat path "c") dir) outputs))
        (should (file-equal-p (expand-file-name path dir)
                              (expand-file-name path core-service-bytecode-root)))))
    (should-not (file-equal-p dir core-service-bytecode-root))
    (dolist (source (cons (expand-file-name "progmodes/eglot.el" core-service-bytecode-root)
                          (directory-files core-service-bytecode-root t "\\`cf-emacs-.*\\.el\\'")))
      (let ((link (expand-file-name (file-name-nondirectory source) dir)))
        (should (file-equal-p link source))
        (should (member (concat link "c") outputs))))
    (dolist (output outputs)
      (let* ((name (file-name-sans-extension (file-relative-name output dir)))
             (feature (intern name))
             (source (substring output 0 -1)))
        (should (file-exists-p output))
        (should-not (file-newer-than-file-p source output))
        (should (file-equal-p (locate-library name) output))
        (should (file-equal-p (find-library-name name) source))
        (require feature)
        (should (file-equal-p (feature-file feature) output))))
    (require 'memory-report)
    (with-temp-buffer
      (memory-report-object-size nil)
      (insert "漢𠀀")
      (narrow-to-region 1 2)
      (should (= 7 (car (memory-report--buffer-data (current-buffer)))))
      (should (= (point-max) 2)))
    (dolist (command '(eglot-format-review eglot-rename-review eglot-rename-undo
                       cf-emacs-workspace-edit cf-emacs-workspace-undo
                       cf-emacs-chez-load cf-emacs-chez-transaction))
      (should (byte-code-function-p (symbol-function command))))))
