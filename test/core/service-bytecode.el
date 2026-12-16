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
    (should-not (file-equal-p dir core-service-bytecode-root))
    (dolist (source (cons (expand-file-name "progmodes/eglot.el" core-service-bytecode-root)
                          (directory-files core-service-bytecode-root t "\\`cf-emacs-.*\\.el\\'")))
      (let ((link (expand-file-name (file-name-nondirectory source) dir)))
        (should (file-equal-p link source))
        (should (member (concat link "c") outputs))))
    (dolist (output outputs)
      (let* ((name (file-name-base output))
             (feature (intern name))
             (source (substring output 0 -1)))
        (should (file-exists-p output))
        (should-not (file-newer-than-file-p source output))
        (should (file-equal-p (locate-library name) output))
        (should (file-equal-p (find-library-name name) source))
        (require feature)
        (should (file-equal-p (feature-file feature) output))))
    (dolist (command '(eglot-format-review eglot-rename-review eglot-rename-undo))
      (should (byte-code-function-p (symbol-function command))))))
