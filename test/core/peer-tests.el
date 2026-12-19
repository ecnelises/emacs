;;; peer-tests.el --- Independent branch sessions -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(require 'ert)
(require 'cf-emacs-peer)

(ert-deftest cf-peer-window-resources ()
  (save-window-excursion
    (with-temp-buffer
      (insert "前中\n😀abc後")
      (narrow-to-region 2 8)
      (let* ((win (selected-window))
             (grant (cf-emacs-peer-resources :window win)))
        (should-error (cf-emacs-peer-open "wrong" nil grant))
        (should-error (cf-emacs-peer-open
                       "live" nil (cf-emacs-peer-resources :file (cf-emacs-buffer-snapshot))))
        (set-window-buffer win (current-buffer))
        (set-window-start win 4 t)
        (goto-char 5)
        (let* ((peer (cf-emacs-peer-open "window" nil grant))
               (view (cf-emacs-peer-query peer 0 "window")))
          (should (equal (cf-emacs-peer-query peer 0 "services") ["window"]))
          (should (equal view (vector 2 3 (window-body-width win)
                                      (window-body-height win) (window-hscroll win))))
          (aset view 0 99)
          (set-window-start win 2 t)
          (goto-char 6)
          (cf-emacs-peer-move peer 0 0)
          (should-error (cf-emacs-peer-query peer 0 "window"))
          (cf-emacs-peer-edit peer 1 [[2 2 "新字"]])
          (should (equal [2 5] (seq-take (cf-emacs-peer-query peer 2 "window") 2)))
          (cf-emacs-peer-edit peer 2 [[0 4 "x"]])
          (should (equal [0 2] (seq-take (cf-emacs-peer-query peer 3 "window") 2)))
          (should (= 6 (point)))
          (should (= 2 (window-start win)))
          (cf-emacs-peer-close peer)
          (should-error (cf-emacs-peer-query peer 3 "services")))))))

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

(ert-deftest cf-peer-window-navigation ()
  (save-window-excursion
    (with-temp-buffer
      (insert "前中\n😀abc後")
      (narrow-to-region 2 8)
      (let* ((win (selected-window))
             (grant (cf-emacs-peer-resources :window win :navigate t)))
        (set-window-buffer win (current-buffer))
        (set-window-start win 2 t)
        (goto-char 3)
        (should-error (cf-emacs-peer-open "missing" nil (cf-emacs-peer-resources :navigate t)))
        (let ((peer (cf-emacs-peer-open "navigation" nil grant)))
          (unwind-protect
              (progn
                (should (equal ["window" "navigate"] (cf-emacs-peer-query peer 0 "services")))
                (should (equal [0 2 0 2] (cf-emacs-peer-query peer 0 "line-at" 1)))
                (should (equal [1 2 2 6] (cf-emacs-peer-query peer 0 "line-at" 6)))
                (should (equal [2 6] (cf-emacs-peer-query peer 0 "line-range" 1)))
                (should-error (cf-emacs-peer-query peer 0 "line-range" 2))
                (should-error (cf-emacs-peer-query peer 0 "line-at" 7))
                (should-error (cf-emacs-peer-navigate peer 0 1 2))
                (should-error (cf-emacs-peer-navigate peer 0 2 1))
                (should-error (cf-emacs-peer-navigate peer 0 7))
                (should (= (point) 3))
                (cf-emacs-peer-move peer 0 4)
                (should-error (cf-emacs-peer-navigate peer 0 3))
                (should (eq :navigated (cf-emacs-peer-navigate peer 1 3 2)))
                (should (= (window-start win) 4))
                (should (= (point) 5))
                (should (= (cf-emacs-peer-cursor peer) 4))
                (should-error (cf-emacs-peer-navigate peer 1 0))
                (should (equal ["window"] (cf-emacs-peer-query peer 1 "services"))))
            (cf-emacs-peer-close peer)))
        (let ((peer (cf-emacs-peer-open "edited" nil grant)))
          (cf-emacs-peer-edit peer 0 [[0 0 "a\n"]])
          (should (equal [1 3 2 4] (cf-emacs-peer-query peer 1 "line-at" 2)))
          (should-error (cf-emacs-peer-navigate peer 1 2))
          (cf-emacs-peer-close peer))))))

(ert-deftest cf-peer-window-staleness ()
  (dolist (action '(select scroll horizontal switch resize close narrow edit move))
    (save-window-excursion
      (delete-other-windows)
      (with-temp-buffer
        (insert "one\ntwo\nthree\n")
        (let* ((window (split-window-below))
               (grant (cf-emacs-peer-resources :window window :navigate t)))
          (set-window-buffer window (current-buffer))
          (set-window-start window 1 t)
          (set-window-point window 2)
          (let ((peer (cf-emacs-peer-open "target" nil grant)))
            (unwind-protect
                (progn
                  (pcase action
                    ('select (select-window window))
                    ('scroll (set-window-start window 5 t))
                    ('horizontal (set-window-hscroll window 3))
                    ('switch (set-window-buffer window (window-buffer (selected-window))))
                    ('resize (window-resize window 1))
                    ('close (delete-window window))
                    ('narrow (narrow-to-region 1 6))
                    ('edit (insert "new"))
                    ('move (set-window-point window 4)))
                  (let ((before (and (window-live-p window) (window-point window))))
                    (should-error (cf-emacs-peer-navigate peer 0 5))
                    (when before (should (= before (window-point window))))))
              (cf-emacs-peer-close peer))))))))

(ert-deftest cf-peer-copy-range ()
  (with-temp-buffer
    (insert "Z😀中ab後")
    (narrow-to-region 2 6)
    (let ((peer (cf-emacs-peer-open "overlap")))
      (unwind-protect
          (progn
            (dolist (source '("file" "process" "other"))
              (should-error (cf-emacs-peer-copy-range peer 0 source 0 1 0)))
            (should-error (cf-emacs-peer-copy-range peer 0 "buffer" 0 5 0))
            (should-error (cf-emacs-peer-copy-range peer 0 "buffer" 1 0 0))
            (should-error (cf-emacs-peer-copy-range peer 0 "buffer" 0 1 5))
            (should (= 1 (cf-emacs-peer-copy-range peer 0 "buffer" 0 3 1)))
            (should-error (cf-emacs-peer-copy-range peer 0 "buffer" 0 1 0))
            (should (equal "😀😀中a中ab" (cf-emacs-snapshot-text (cf-emacs-peer-snapshot peer))))
            (should (= 2 (cf-emacs-peer-copy-range peer 1 "buffer" 4 7 7)))
            (should (equal "😀😀中a中ab中ab" (cf-emacs-snapshot-text (cf-emacs-peer-snapshot peer))))
            (should (equal "😀中ab" (buffer-string))))
        (cf-emacs-peer-close peer)))))

(ert-deftest cf-peer-large-fragment-review ()
  (with-temp-buffer
    (let ((text (make-string 300000 ?漢)))
      (insert text)
      (let* ((peer (cf-emacs-peer-open "copy"))
             (before (nth 4 (memory-use-counts))) review)
        (unwind-protect
            (progn
              (cf-emacs-peer-copy-range peer 0 "buffer" 0 300000 0)
              (setq review (cf-emacs-peer-review peer 1))
              (should (< (- (nth 4 (memory-use-counts)) before) 100000))
              (with-current-buffer review
                (should (= 300000 (internal--snapshot-length
                                   (aref (aref cf-emacs-review--edits 0) 2)))))
              ;; Restore the original text using only the copied run.
              (cf-emacs-peer-edit peer 1 [[300000 600000 ""]])
              (should (equal 0 (cf-emacs-peer-review peer 2)))
              (cf-emacs-peer-edit peer 2 [[299999 300000 "字"]])
              (let ((changed (cf-emacs-peer-review peer 3)))
                (unwind-protect
                    (with-current-buffer changed
                      (should (equal "漢字" (cf-emacs-snapshot-text
                                             (cf-emacs-review-snapshot) 299998 300000))))
                  (kill-buffer changed))))
          (when (buffer-live-p review) (kill-buffer review))
          (cf-emacs-peer-close peer))))))

;;; peer-tests.el ends here
