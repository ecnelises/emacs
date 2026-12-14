;;; window-roots-tests.el --- Restore windows across GC -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(require 'ert)
(require 'cl-lib)

(ert-deftest core-window-restore-callback ()
  (save-window-excursion
    (delete-other-windows)
    (let ((a (generate-new-buffer " *window a*"))
          (b (generate-new-buffer " *window b*"))
          (record (symbol-function 'record-window-buffer))
          (calls 0))
      (unwind-protect
          (let ((left (selected-window))
                (right (split-window-right)))
            (set-window-buffer left a)
            (set-window-buffer right b)
            (let ((saved (current-window-configuration)))
              (set-window-buffer left b)
              (set-window-buffer right a)
              ;; Nonlocal exit before the tree is rebuilt must pop the roots.
              (cl-letf (((symbol-function 'record-window-buffer)
                         (lambda (&rest _) (throw 'exit 'caught))))
                (should (eq (catch 'exit (set-window-configuration saved))
                            'caught)))
              (garbage-collect)
              (cl-letf (((symbol-function 'record-window-buffer)
                         (lambda (window)
                           (setq calls (1+ calls))
                           (garbage-collect)
                           (funcall record window))))
                (should (set-window-configuration saved)))
              (should (>= calls 2))
              (should (eq (window-buffer left) a))
              (should (eq (window-buffer right) b))))
        (kill-buffer a)
        (kill-buffer b)))))

(ert-deftest core-popup-unwind ()
  (skip-unless (fboundp 'x-popup-menu))
  (let ((x-pre-popup-menu-hook
         (list (lambda () (garbage-collect) (throw 'popup 'caught)))))
    (dotimes (_ 2)
      (should (eq (catch 'popup
                    (x-popup-menu (list '(0 0) (selected-frame))
                                  '("Title" ("Pane" ("Item" . item)))))
                  'caught))))
  (garbage-collect))
