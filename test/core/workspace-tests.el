;;; workspace-tests.el --- Atomic buffer edits -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'ert)
(require 'cf-emacs-workspace)

(defmacro cf-workspace-test-with (a b &rest body)
  (declare (indent 2))
  `(let ((,a (generate-new-buffer " *workspace one*"))
         (,b (generate-new-buffer " *workspace two*")))
     (unwind-protect
         (progn
           (dolist (target (list ,a ,b))
             (with-current-buffer target
               (buffer-enable-undo)
               (insert "abc😀")
               (set-buffer-modified-p nil)))
           (with-current-buffer ,a ,@body))
       (dolist (target (list ,a ,b))
         (when (buffer-live-p target) (kill-buffer target))))))

(defun cf-workspace-test-plan (a b)
  (list (cons (cf-emacs-buffer-snapshot a) [[0 1 "中"]])
        (cons (cf-emacs-buffer-snapshot b) [[1 2 "long"]])))

(ert-deftest cf-workspace-inverse-order-and-narrowing ()
  (cf-workspace-test-with a b
    (narrow-to-region 2 5)
    (should (= 2 (cf-emacs-workspace-edit
                  (list (cons (cf-emacs-buffer-snapshot a) [[0 1 ""] [1 2 ""] [2 2 "z"]])
                        (cons (cf-emacs-buffer-snapshot b) [[0 0 "x"] [0 0 "y"] [2 4 ""]]))
                  t)))
    (should (equal (buffer-string) "z😀"))
    (with-current-buffer b
      (should (equal (buffer-string) "xyab"))
      (should (= 2 (cf-emacs-workspace-undo)))
      (should (equal (buffer-string) "abc😀")))
    (should (equal (buffer-string) "bc😀"))
    (widen)
    (should (equal (buffer-string) "abc😀"))
    (should-error (cf-emacs-workspace-undo) :type 'user-error)))

(ert-deftest cf-workspace-dependencies-and-frozen-review ()
  (cf-workspace-test-with a b
    (let* ((replacement (copy-sequence "new"))
           (plan (list (cons (cf-emacs-buffer-snapshot a) (vector (vector 0 1 replacement)))
                       (cons (cf-emacs-buffer-snapshot b) [])))
           (review (cf-emacs-workspace-edit plan)))
      (aset replacement 0 ?X)
      (with-current-buffer b
        (buffer-disable-undo)
        (setq buffer-read-only t))
      (with-current-buffer review (should (= 1 (cf-emacs-workspace-apply))))
      (should (equal (buffer-string) "newbc😀"))
      (with-current-buffer b
        (should (eq t buffer-undo-list))
        (should-not cf-emacs-workspace--history)
        (setq buffer-read-only nil)
        (insert "!"))
      (should (= 1 (cf-emacs-workspace-undo)))
      (setcar (car plan) (cf-emacs-buffer-snapshot a))
      (should-error (cf-emacs-workspace-edit plan t) :type 'user-error)
      (should (equal (buffer-string) "abc😀"))
      (should (zerop (cf-emacs-workspace-edit (list (cons (cf-emacs-buffer-snapshot) []))))))))

(ert-deftest cf-workspace-preflight ()
  (dolist (failure '(stale narrowed dead readonly undo alias nested))
    (cf-workspace-test-with a b
      (let ((plan (cf-workspace-test-plan a b))
            (tick (buffer-chars-modified-tick))
            (cf-emacs--committing (and (eq failure 'nested) (list b))))
        (with-current-buffer b
          (pcase failure
            ('stale (insert "x"))
            ('narrowed (narrow-to-region 1 2))
            ('dead (kill-buffer b))
            ('readonly (setq buffer-read-only t))
            ('undo (buffer-disable-undo))
            ('alias (setcar (cadr plan)
                            (cf-emacs-buffer-snapshot
                             (make-indirect-buffer a " *workspace alias*"))))))
        (should-error (cf-emacs-workspace-edit plan t))
        (should (= tick (buffer-chars-modified-tick)))
        (should-not cf-emacs-workspace--history)))))

(ert-deftest cf-workspace-late-failure ()
  (dolist (failure '(hook quit earlier dependency))
    (cf-workspace-test-with a b
      (let ((plan (cf-workspace-test-plan a b))
            (undo buffer-undo-list) seen)
        (when (eq failure 'dependency) (setcdr (car plan) []))
        (with-current-buffer b
          (add-hook 'after-change-functions
                    (lambda (&rest _)
                      (with-current-buffer a
                        (setq seen (buffer-string))
                        (pcase failure
                          ('hook (error "Fail in second buffer"))
                          ('quit (signal 'quit nil))
                          (_ (insert "!")))))
                    nil t))
        (if (eq failure 'quit)
            (should (eq 'quit (condition-case nil (cf-emacs-workspace-edit plan t)
                                (quit 'quit))))
          (should-error (cf-emacs-workspace-edit plan t)))
        (should (equal seen (if (eq failure 'dependency) "abc😀" "中bc😀")))
        (should (eq undo buffer-undo-list))
        (dolist (buffer (list a b))
          (with-current-buffer buffer
            (should (equal "abc😀" (buffer-string)))
            (should-not (buffer-modified-p))
            (should-not cf-emacs-workspace--history)))))))

(ert-deftest cf-workspace-undo-retry ()
  (cf-workspace-test-with a b
    (should (= 2 (cf-emacs-workspace-edit (cf-workspace-test-plan a b) t)))
    (let ((fail (lambda (&rest _) (error "Fail inverse"))))
      (with-current-buffer b (add-hook 'before-change-functions fail nil t))
      (should-error (cf-emacs-workspace-undo))
      (should (equal "中bc😀" (buffer-string)))
      (with-current-buffer b
        (should (equal "alongc😀" (buffer-string)))
        (remove-hook 'before-change-functions fail t)
        (setq buffer-read-only t))
      (should-error (cf-emacs-workspace-undo) :type 'buffer-read-only)
      (with-current-buffer b (setq buffer-read-only nil))
      (should (= 2 (cf-emacs-workspace-undo)))
      (should (equal "abc😀" (buffer-string)))
      (should (equal "abc😀" (with-current-buffer b (buffer-string)))))))

(ert-deftest cf-workspace-history-lifetime ()
  (dolist (action '(edit undo kill mode overlap))
    (cf-workspace-test-with a b
      (cf-emacs-workspace-edit (cf-workspace-test-plan a b) t)
      (with-current-buffer b
        (put-text-property 1 2 'face 'bold)
        (should cf-emacs-workspace--history)
        (pcase action
          ('edit (insert "!"))
          ('undo (undo-only 1))
          ('kill (kill-buffer b))
          ('mode (text-mode))
          ('overlap (cf-emacs-workspace-edit
                     (list (cons (cf-emacs-buffer-snapshot) [[0 0 "x"]])) t))))
      (should-not cf-emacs-workspace--history)
      (should-error (cf-emacs-workspace-undo) :type 'user-error)
      (should (equal (buffer-string) "中bc😀")))))

(ert-deftest cf-workspace-failed-overlap-preserves-undo ()
  (cf-workspace-test-with a b
    (cf-emacs-workspace-edit (cf-workspace-test-plan a b) t)
    (with-current-buffer b
      (add-hook 'before-change-functions #'error nil t))
    (should-error (cf-emacs-workspace-edit (cf-workspace-test-plan a b) t))
    (with-current-buffer b (remove-hook 'before-change-functions #'error t))
    (should (= 2 (cf-emacs-workspace-undo)))
    (should (equal "abc😀" (buffer-string)))
    (should (equal "abc😀" (with-current-buffer b (buffer-string))))))
