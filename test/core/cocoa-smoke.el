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

(ert-deftest core-cocoa-input-substrings ()
  (skip-unless (eq window-system 'ns))
  (save-window-excursion
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (let* ((text "😀中e\u0301😺\0a𝄞")
             (offsets (vconcat (cons 0 (cl-loop with n = 0 for c across text
                                                  collect (cl-incf n (if (> c #xffff) 2 1))))))
             (units (aref offsets (length text))))
        (insert "X" text "Y")
        (narrow-to-region 2 (1- (point-max)))
        (dotimes (gap (1+ (length text)))
          (goto-char (+ gap (point-min)))
          (insert ".")
          (delete-char -1)
          (should (equal (ns-text-input-range) (cons (aref offsets gap) 0)))
          (dotimes (start (+ units 2))
            (dotimes (len (+ units 2))
              (let* ((end (min units (+ start len)))
                     (expected
                      (when (and (> len 0) (< start units))
                        (let ((first (cl-position-if (lambda (n) (<= n start))
                                                     offsets :from-end t))
                              (last (cl-position-if (lambda (n) (>= n end)) offsets)))
                          (list (aref offsets first)
                                (- (aref offsets last) (aref offsets first))
                                (substring text first last))))))
                (should (equal (ns-text-input-substring start len) expected))))))
        (should (equal (ns-text-input-substring 1 most-positive-fixnum)
                       (list 0 units text)))
        (should-not (ns-text-input-substring most-positive-fixnum 1))
        (should-error (ns-text-input-substring -1 2) :type 'wrong-type-argument)
        (with-temp-buffer
          (insert "Unrelated")
          (should (equal (ns-text-input-substring 0 units) (list 0 units text)))))
      (widen)
      (erase-buffer)
      (should-not (ns-text-input-substring 0 1))
      (set-buffer-multibyte nil)
      (insert "abc")
      (should (equal (ns-text-input-substring 1 10) '(1 2 "bc"))))))

(ert-deftest core-cocoa-composition ()
  (save-window-excursion
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (insert "A旧B")
      (goto-char 2)
      (set-mark 3)
      (setq mark-active t)
      (redisplay t)
      (let ((tick (buffer-chars-modified-tick)) result)
        (core-cocoa-input-probe t)
        (with-timeout (5 (ert-fail "AppKit composition timeout"))
          (while (not (setq result (core-cocoa-input-probe)))
            (accept-process-output nil 0.02)))
        (should (equal result "ok"))
        (should (equal (buffer-string) "A旧B"))
        (should (= tick (buffer-chars-modified-tick)))))))

(ert-deftest core-cocoa-private-input ()
  (skip-unless (eq window-system 'ns))
  (let (checked context value)
    (let ((unread-command-events (list ?\r)))
      (minibuffer-with-setup-hook
          (lambda ()
            (insert "ordinary")
            (setq context (ns-text-input-substring 0 100)
                  value (ns-accessibility-text)
                  checked t))
        (read-from-minibuffer "Test prompt ")))
    (should checked)
    (should-not context)
    (should (string-suffix-p "ordinary" value)))
  (let ((unread-command-events (list ?\r))
        password-value)
    (minibuffer-with-setup-hook
        (lambda ()
          (insert "dummy")
          (with-temp-buffer
            (setq password-value (ns-accessibility-text))))
      (read-passwd "Test password "))
    (should (equal password-value "")))
  (save-window-excursion
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (insert "private")
      (setq-local text-conversion-style 'password)
      (should-not (ns-text-input-substring 0 20))
      (should (equal (ns-accessibility-text) "")))))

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
        (let* ((tests
                (append (when (fboundp 'core-cocoa-input-probe)
                          '(core-cocoa-composition))
                        '(core-cocoa-input-substrings core-cocoa-private-input
                          core-cocoa-text-ranges test-line-spacing
                          xdisp-test-format-mode-line core-window-restore-callback
                          core-cocoa-tip-reentry core-cocoa-delete-popup-frame
                          core-cocoa-switch-frame)))
               (stats (ert-run-tests-batch (cons 'member tests))))
          (dolist (name tests)
            (let* ((test (ert-get-test name))
                   (result (ert-test-most-recent-result test)))
              (unless (ert-test-result-expected-p test result)
                (princ (format "%s failed with %S\n" name
                               (if (ert-test-result-with-condition-p result)
                                   (ert-test-result-with-condition-condition result)
                                 result))
                       'external-debugging-output))))
          (princ (format "Cocoa tests: %d expected, %d unexpected, %d skipped\n"
                         (ert-stats-completed-expected stats)
                         (ert-stats-completed-unexpected stats)
                         (ert-stats-skipped stats))
                 'external-debugging-output)
          (kill-emacs (if (= (length tests) (ert-stats-completed-expected stats)) 0 1))))
    (error
     (princ (error-message-string err) 'external-debugging-output)
     (kill-emacs 2))))
