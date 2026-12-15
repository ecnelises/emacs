;;; services-tests.el --- Fork services -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(require 'ert)
(require 'cf-emacs-refactoring)

(defconst cf-test-script
  (expand-file-name "../../tools/chez/trim.ss" (file-name-directory load-file-name)))

(defun cf-test-slow ()
  (interactive)
  (sleep-for 0.003))

(ert-deftest cf-command-jank ()
  (should (cf-emacs-capability-p 'command-jank))
  (should-not (cf-emacs-capability-p 'unknown))
  (command-jank-samples t)
  (let ((command-jank-threshold 1)
        (overriding-terminal-local-map (make-sparse-keymap)))
    (define-key overriding-terminal-local-map "x" #'cf-test-slow)
    (execute-kbd-macro "x" 66)
    (garbage-collect)
    (let ((events (command-jank-samples t)))
      (should (= 64 (length events)))
      (should (eq 'cf-test-slow (caar events)))
      (should (>= (cdar events) 1)))
    (let ((command-jank-threshold 0))
      (execute-kbd-macro "x"))
    (should-not (command-jank-samples))))

(ert-deftest cf-edit-validation ()
  (with-temp-buffer
    (buffer-enable-undo)
    (insert "abcdef")
    (let ((tick (buffer-chars-modified-tick)))
      (dolist (bad '(nil [[0 1 "ok"] [0 2 "overlap"]] [[0 7 "outside"]]
                     [[-1 0 ""]] [[1 1 1]] [[0 1.5 ""]] [[0 1 "x" 2]]))
        (should-error (cf-emacs--apply tick 1 7 bad)))
      (narrow-to-region 2 7)
      (should-error (cf-emacs--apply tick 1 7 []))
      (widen)
      (put-text-property 1 2 'read-only t)
      (should-error (cf-emacs--apply tick 1 7 [[0 1 "x"] [4 5 "y"]])
                    :type 'text-read-only)
      (should (equal (buffer-string) "abcdef")))))

(ert-deftest cf-edit-offsets-and-undo ()
  (with-temp-buffer
    (buffer-enable-undo)
    (insert "A😀中B")
    (narrow-to-region 2 4)
    (cf-emacs--apply (buffer-chars-modified-tick) 2 4 [[0 1 "hi"] [2 2 "!"]])
    (widen)
    (should (equal (buffer-string) "Ahi中!B"))
    (undo-only 1)
    (should (equal (buffer-string) "A😀中B"))))

(ert-deftest cf-chez-round-trip ()
  (skip-unless (cf-emacs-capability-p 'chez-snapshot))
  (dolist (stale '(nil t))
    (with-temp-buffer
      (buffer-enable-undo)
      (insert "😀中  \n#.(error)\t\nlast ")
      (let* ((before (buffer-string))
             result
             (proc (cf-emacs-chez-edit cf-test-script (lambda (r) (setq result r)))))
        (when stale (insert "new"))
        (with-timeout (5 (ert-fail "Timed out"))
          (while (not result) (accept-process-output proc 0.05)))
        (if stale
            (progn
              (should (equal result '(error "Stale buffer snapshot")))
              (should (equal (buffer-string) (concat before "new"))))
          (should (equal result 3))
          (should (equal (buffer-string) "😀中\n#.(error)\nlast"))
          (undo-only 1)
          (should (equal (buffer-string) before)))))))
