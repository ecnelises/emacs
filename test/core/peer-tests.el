;;; peer-tests.el --- Independent branch sessions -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(require 'ert)
(require 'cf-emacs-peer)

(ert-deftest cf-peer-isolation ()
  (should (cf-emacs-capability-p 'local-peer))
  (with-temp-buffer
    (buffer-enable-undo)
    (insert "X😀abc中\nY")
    (narrow-to-region 2 8)
    (goto-char 4)
    (let ((one (cf-emacs-peer-open "one"))
          (two (cf-emacs-peer-open "two"))
          (undo buffer-undo-list) a b)
      (unwind-protect
          (progn
            (should (= 2 (cf-emacs-peer-cursor one)))
            (should (= 1 (cf-emacs-peer-move two 0 6)))
            (should-error (cf-emacs-peer-move two 1 7))
            (should-error (cf-emacs-peer-edit two 0 [[0 0 "late"]]))
            (should-error (cf-emacs-peer-edit one 0 [[0 3 "a"] [2 3 "b"]]))
            (should (= 0 (cf-emacs-peer-revision one)))
            (should (= 1 (cf-emacs-peer-edit one 0 [[1 3 "Z"] [4 5 "Q"]])))
            (should (= 2 (cf-emacs-peer-cursor one)))
            (should (= 2 (cf-emacs-peer-edit one 1 [[2 2 "A"] [2 2 "B"]])))
            (should (= 4 (cf-emacs-peer-cursor one)))
            (should (= 3 (cf-emacs-peer-edit one 2 [[1 4 "e\u0301"]])))
            (should (= 3 (cf-emacs-peer-cursor one)))
            (should (= 2 (cf-emacs-peer-edit two 1 [[0 1 ""]])))
            (should (= 5 (cf-emacs-peer-cursor two)))
            (setq a (cf-emacs-peer-review one 3)
                  b (cf-emacs-peer-review two 2))
            (should (eq undo buffer-undo-list))
            (should (= 4 (point)))
            (should (equal "😀abc中\n" (buffer-string)))
            (cf-emacs-peer-edit one 3 [[0 0 "future"]])
            (cf-emacs-peer-close one)
            (should-error (cf-emacs-peer-revision one))
            (with-current-buffer a
              (should (equal (cf-emacs-snapshot-text (cf-emacs-review-snapshot))
                             "😀e\u0301cQ\n"))
              (should (= 2 (cf-emacs-review-apply))))
            (with-current-buffer b (should-error (cf-emacs-review-apply)))
            (should-error (cf-emacs-peer-review two 2))
            (should (equal "abc中\n" (cf-emacs-snapshot-text (cf-emacs-peer-snapshot two))))
            (widen)
            (should (equal "X😀e\u0301cQ\nY" (buffer-string)))
            (undo-only 1)
            (should (equal "X😀abc中\nY" (buffer-string))))
        (dolist (review (list a b)) (when (buffer-live-p review) (kill-buffer review)))
        (cf-emacs-peer-close one)
        (cf-emacs-peer-close two)))))

(ert-deftest cf-peer-compose ()
  (let ((random (cl-make-random-state 6249)))
    (dolist (initial '("" "ab中\n😀\0e\u0301" "0123456789abcdef"))
      (with-temp-buffer
        (insert initial)
        (let ((peer (cf-emacs-peer-open "compose"))
              (expected initial))
          (dotimes (revision 120)
            (let* ((size (length expected))
                   (a (cl-random (1+ size) random))
                   (b (+ a (cl-random (1+ (- size a)) random)))
                   (c (+ b (cl-random (1+ (- size b)) random)))
                   (text (aref ["" "中" "abc" "😀\n" "\0"] (cl-random 5 random))))
              (cf-emacs-peer-edit peer revision
                                  (vector (vector a b text) (vector c c "x")))
              (setq expected (concat (substring expected 0 a) text
                                     (substring expected b c) "x" (substring expected c)))
              (when (zerop (% revision 30)) (garbage-collect))
              (should (equal (cf-emacs-snapshot-text (cf-emacs-peer-snapshot peer))
                             expected))
              (let ((review (cf-emacs-peer-review peer (1+ revision))))
                (if (equal initial expected)
                    (should (equal review 0))
                  (unwind-protect
                      (with-current-buffer review
                        (should (equal (cf-emacs-snapshot-text (cf-emacs-review-snapshot))
                                       expected)))
                    (kill-buffer review))))))
          (should (equal initial (buffer-string)))
          (cf-emacs-peer-close peer))))))

(ert-deftest cf-peer-sparse-review ()
  (with-temp-buffer
    (insert (make-string 1000000 ?a))
    (let* ((peer (cf-emacs-peer-open "sparse"))
           (original (cf-emacs-peer-snapshot peer))
           (before (nth 4 (memory-use-counts)))
           review)
      (unwind-protect
          (progn
            (cf-emacs-peer-edit peer 0 [[10 11 "abc"] [999990 999991 "😀"]])
            (cf-emacs-peer-edit peer 1 [[11 12 "中"] [999992 999993 "Z"]])
            (setq review (cf-emacs-peer-review peer 2))
            ;; Count Lisp string characters through review creation.
            (should (< (- (nth 4 (memory-use-counts)) before) 100000))
            (should (equal (cf-emacs-snapshot-text original 10 13) "aaa"))
            (with-current-buffer review
              (should (equal cf-emacs-review--edits
                             [[10 11 "a中c"] [999990 999991 "Z"]]))
              (cf-emacs-review-next)
              (cf-emacs-review-toggle)
              (should (equal (cf-emacs-snapshot-text (cf-emacs-review-snapshot)
                                                     999992 999993)
                             "a"))))
        (when (buffer-live-p review) (kill-buffer review))
        (cf-emacs-peer-close peer)))))

(ert-deftest cf-peer-revert ()
  (with-temp-buffer
    (insert "abc")
    (let ((peer (cf-emacs-peer-open "revert")))
      (cf-emacs-peer-edit peer 0 [[0 0 "X"] [1 2 "Y"] [3 3 "Z"]])
      (cf-emacs-peer-edit peer 1 [[0 1 ""] [2 3 "b"] [4 5 ""]])
      (should (equal 0 (cf-emacs-peer-review peer 2)))
      (cf-emacs-peer-close peer))))

;;; peer-tests.el ends here
