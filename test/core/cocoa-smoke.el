;;; cocoa-smoke.el --- Run in an isolated graphical process -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;; Cocoa may start in the home directory. Resolve tests from this file.
(defconst core-cocoa-test-directory (file-name-directory load-file-name))

(defun core-check-cocoa-and-exit ()
  "Run the Cocoa checks and terminate the dedicated test process."
  (condition-case err
      (let ((dir core-cocoa-test-directory))
        (unless (and (eq window-system 'ns) (display-graphic-p))
          (error "No graphical Cocoa frame"))
        (require 'ert)
        (load-file (expand-file-name "../src/buffer-tests.el" dir))
        (load-file (expand-file-name "window-roots-tests.el" dir))
        (let ((stats (ert-run-tests-batch
                      '(member test-line-spacing core-window-restore-callback))))
          (princ (format "Cocoa tests: %d expected, %d unexpected, %d skipped\n"
                         (ert-stats-completed-expected stats)
                         (ert-stats-completed-unexpected stats)
                         (ert-stats-skipped stats))
                 'external-debugging-output)
          (kill-emacs (if (= 2 (ert-stats-completed-expected stats)) 0 1))))
    (error
     (princ (error-message-string err) 'external-debugging-output)
     (kill-emacs 2))))
