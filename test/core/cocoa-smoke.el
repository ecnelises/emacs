;;; cocoa-smoke.el --- Run in an isolated graphical process -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'ert)
(require 'cl-lib)

(ert-deftest core-cocoa-text-ranges ()
  (skip-unless (eq window-system 'ns))
  (save-window-excursion
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (insert "X😀中e\u0301😺Y")
      ;; Leave the gap between the two supplementary characters.
      (goto-char 4)
      (insert ".")
      (delete-char -1)
      (narrow-to-region 2 7)
      (setq mark-active nil)
      (should (equal (ns-text-input-range) '(3 . 0)))
      (set-mark 7)
      (setq mark-active t)
      (should (equal (ns-text-input-range) '(3 . 4)))
      (should (equal (ns-accessibility-text nil t) "e\u0301😺"))
      (exchange-point-and-mark)
      (should (equal (ns-text-input-range) '(3 . 4)))
      (set-marker (mark-marker) 1)
      (should (equal (ns-text-input-range) '(0 . 7)))
      (with-temp-buffer
        (insert "Wrong buffer")
        (should (equal (ns-accessibility-text) "😀中e\u0301😺"))
        (should (equal (ns-accessibility-text nil t) "😀中e\u0301😺")))
      (set-marker (mark-marker) nil)
      (should (equal (ns-text-input-range) '(7 . 0)))
      (should (equal (ns-accessibility-text nil t) "")))))

(ert-deftest core-cocoa-tip-reentry ()
  (skip-unless (eq window-system 'ns))
  (let ((use-system-tooltips nil)
        (cancel (symbol-function 'cancel-timer))
        (calls 0))
    (unwind-protect
        (progn
          (x-show-tip "GC test" nil nil 30)
          (cl-letf (((symbol-function 'cancel-timer)
                     (lambda (timer)
                       (funcall cancel timer)
                       (cl-incf calls)
                       (garbage-collect)
                       (when (= calls 1) (x-hide-tip)))))
            (x-show-tip "GC test" nil nil 30 10 10))
          (should (= calls 1))
          (should-not (x-hide-tip)))
      (x-hide-tip))))

(ert-deftest core-cocoa-delete-popup-frame ()
  (skip-unless (eq window-system 'ns))
  (let* ((frame (make-frame '((visibility . nil))))
         (x-pre-popup-menu-hook
          (list (lambda () (delete-frame frame t) (garbage-collect)))))
    (unwind-protect
        (progn
          (should-not (x-popup-menu (list '(0 0) frame)
                                    '("Title" ("Pane" ("Item" . item)))))
          (should-not (frame-live-p frame)))
      (when (frame-live-p frame) (delete-frame frame t)))))

(ert-deftest core-cocoa-switch-frame ()
  (skip-unless (eq window-system 'ns))
  (let* ((original (selected-frame))
         (frame (make-frame '((visibility . nil) (minibuffer . only))))
         (mru (symbol-function 'get-mru-window))
         (called nil))
    (unwind-protect
        (progn
          (select-frame original)
          (cl-letf (((symbol-function 'get-mru-window)
                     (lambda (&rest args)
                       (setq called t)
                       (garbage-collect)
                       (apply mru args))))
            (select-frame frame))
          (should called)
          (should (eq (selected-frame) frame))
          (should (eq (selected-window) (frame-selected-window frame))))
      (select-frame original)
      (delete-frame frame t))))

;; Cocoa may start in the home directory. Resolve tests from this file.
(defconst core-cocoa-test-directory (file-name-directory load-file-name))

(defun core-check-cocoa-and-exit ()
  "Run the Cocoa checks and terminate the dedicated test process."
  (condition-case err
      (let ((dir core-cocoa-test-directory))
        (unless (and (eq window-system 'ns) (display-graphic-p))
          (error "No graphical Cocoa frame"))
        (load-file (expand-file-name "../src/buffer-tests.el" dir))
        (load-file (expand-file-name "window-roots-tests.el" dir))
        (load-file (expand-file-name "../src/xdisp-tests.el" dir))
        (let* ((tests '(core-cocoa-text-ranges test-line-spacing xdisp-test-format-mode-line
                        core-window-restore-callback core-cocoa-tip-reentry
                        core-cocoa-delete-popup-frame core-cocoa-switch-frame))
               (stats (ert-run-tests-batch (cons 'member tests))))
          (princ (format "Cocoa tests: %d expected, %d unexpected, %d skipped\n"
                         (ert-stats-completed-expected stats)
                         (ert-stats-completed-unexpected stats)
                         (ert-stats-skipped stats))
                 'external-debugging-output)
          (kill-emacs (if (= (length tests) (ert-stats-completed-expected stats)) 0 1))))
    (error
     (princ (error-message-string err) 'external-debugging-output)
     (kill-emacs 2))))
