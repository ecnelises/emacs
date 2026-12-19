;;; chez-edit-tests.el --- Daily Scheme workflow -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(require 'ert)
(require 'cf-emacs-chez-edit)

(defconst chez-test-script
  (expand-file-name "../../tools/chez/daily.ss" (file-name-directory load-file-name)))

(defmacro chez-test-edit (text &rest body)
  (declare (indent 1))
  `(let ((chez-edit-script chez-test-script) (chez-edit--worker nil)
         (transient-mark-mode t))
     (unwind-protect
         (with-temp-buffer
           (insert ,text)
           (goto-char 1)
           (buffer-enable-undo)
           (chez-edit-reload)
           (chez-edit-mode 1)
           ,@body)
       (chez-edit-stop))))

(ert-deftest cf-chez-daily-line ()
  (chez-test-edit "abc\n中x"
    (chez-edit-goto-line 2)
    (forward-char)
    (chez-edit-duplicate 2)
    (should (equal (buffer-string) "abc\n中x\n中x\n中x"))
    (should (= (point) (1- (point-max))))
    (undo-only 1)
    (should (equal (buffer-string) "abc\n中x"))
    (chez-edit-goto-line 1)
    (chez-edit-duplicate 1)
    (should (= (point) 5))
    (should (equal (buffer-string) "abc\nabc\n中x"))))

(ert-deftest cf-chez-daily-empty ()
  (chez-test-edit ""
    (chez-edit-duplicate 2)
    (should (equal (buffer-string) "\n\n"))
    (should (= (point) 3))))

(ert-deftest cf-chez-daily-region ()
  (chez-test-edit "0ß中x"
    (narrow-to-region 2 4)
    (set-mark 4)
    (chez-edit-upcase)
    (should (equal (buffer-string) "SS中"))
    (should (equal (list (point) (mark)) '(2 5)))
    (chez-edit-duplicate 1)
    (should (equal (list (point) (mark)) '(5 8)))
    (chez-edit-downcase)
    (widen)
    (should (equal (buffer-string) "0SS中ss中x"))))

(ert-deftest cf-chez-daily-comment ()
  (chez-test-edit " a\n\nb\nc"
    (setq-local chez-edit-line-prefix "//")
    (set-mark 7)
    (chez-edit-comment)
    (should (equal (buffer-string) " // a\n\n// b\nc"))
    (chez-edit-comment)
    (should (equal (buffer-string) " a\n\nb\nc"))
    (should (= (mark) 7))
    (chez-edit-select-line)
    (should (= (point) 4))
    (should (= (mark) 1))))

(ert-deftest cf-chez-daily-recovery ()
  (chez-test-edit "a  "
    (should-error (chez-edit-goto-line 9))
    (let ((old chez-edit--worker))
      (let ((chez-edit-script (expand-file-name "editor.ss" (file-name-directory chez-test-script))))
        (should-error (chez-edit-reload)))
      (should (eq old chez-edit--worker))
      (chez-edit-trim)
      (should (equal (buffer-string) "a"))
      (chez-edit-reload)
      (should-not (process-live-p old))
      (delete-process chez-edit--worker)
      (chez-edit-duplicate 1)
      (should (equal (buffer-string) "a\na")))))

(ert-deftest cf-chez-daily-atomic-replace ()
  (chez-test-edit (concat (make-string 8191 ?a) "中ab中ab")
    (let ((first (current-buffer)))
      (with-temp-buffer
        (insert (apply #'concat (make-list 530 "中ab ")))
        (buffer-enable-undo)
        (let ((buffers (vector first (current-buffer))))
          (let ((buffer-read-only t))
            (should-error (chez-edit-replace "中ab" "Z" buffers t))
            (should (with-current-buffer first (string-suffix-p "中ab中ab" (buffer-string)))))
          (chez-edit-replace "中ab" "Z" buffers t)
          (should (equal (buffer-string) (apply #'concat (make-list 530 "Z "))))
          (should (with-current-buffer first (string-suffix-p "ZZ" (buffer-string))))
          (cf-emacs-workspace-undo)
          (should (= (buffer-size) 2120))
          (should (with-current-buffer first (string-suffix-p "中ab中ab" (buffer-string)))))))))

(ert-deftest cf-chez-daily-review ()
  (chez-test-edit "aaaaa"
    (let ((origin (current-buffer)))
      (save-window-excursion
        (let ((review (chez-edit-replace "aa" "" (vector origin))))
          (should (equal "aaaaa" (with-current-buffer origin (buffer-string))))
          (with-current-buffer review (cf-emacs-workspace-apply))
          (should (equal "a" (with-current-buffer origin (buffer-string)))))))))

(ert-deftest cf-chez-daily-mode ()
  (chez-test-edit "x"
    (should (eq (key-binding (kbd "s-d")) 'chez-edit-duplicate))
    (should (eq (key-binding (kbd "C-c e /")) 'chez-edit-comment))
    (chez-edit-mode -1)
    (should-not (eq (key-binding (kbd "s-d")) 'chez-edit-duplicate))))

(ert-deftest cf-chez-daily-keyboard-workflow ()
  (save-window-excursion
    (chez-test-edit "alpha  "
      (let ((one (current-buffer)) (two (generate-new-buffer "chez-two.txt")))
        (unwind-protect
            (progn
              (switch-to-buffer one)
              (with-current-buffer two (insert "alpha") (buffer-enable-undo))
              (execute-kbd-macro (kbd "C-c e t C-c e d"))
              (should (equal (buffer-string) "alpha\nalpha"))
              (execute-kbd-macro
               (vconcat (kbd "C-c e r") "alpha\rbeta\r" (buffer-name two) "\r\r"))
              (should (derived-mode-p 'cf-emacs-workspace-mode))
              (execute-kbd-macro "a")
              (should (equal (with-current-buffer two (buffer-string)) "beta"))
              (switch-to-buffer one)
              (should (equal (buffer-string) "beta\nbeta"))
              (execute-kbd-macro (kbd "C-c e z"))
              (should (equal (buffer-string) "alpha\nalpha"))
              (should (equal (with-current-buffer two (buffer-string)) "alpha")))
          (kill-buffer two))))))

(ert-deftest cf-chez-daily-cancel ()
  (chez-test-edit "abc"
    (chez-edit-reload)
    (let ((old chez-edit--worker))
      (should (eq 'cancelled
                  (condition-case nil
                      (cl-letf (((symbol-function 'accept-process-output)
                                 (lambda (&rest _) (signal 'quit nil))))
                        (chez-edit-duplicate 1))
                    (quit 'cancelled))))
      (should-not (process-live-p old))
      (should (equal "abc" (buffer-string)))
      (chez-edit-duplicate 1)
      (should (equal "abc\nabc" (buffer-string))))))

(ert-deftest cf-chez-profile-install-reload-unload ()
  (let* ((chez-edit-script (expand-file-name "init.ss" (file-name-directory chez-test-script)))
         (old (default-value 'scroll-conservatively))
         (invalid (make-temp-file "chez-bad-" nil ".ss")))
    (unwind-protect
        (progn
          (chez-edit-reload)
          (should (= 8 (default-value 'scroll-conservatively)))
          (should (commandp 'chez-edit-insert-text))
          (should (string-match-p "Insert text" (documentation 'chez-edit-insert-text)))
          (should-not (lookup-key chez-edit-mode-map (kbd "C-c e")))
          (with-temp-file invalid
            (insert "(import (chezscheme))\n(library-directories (cons "
                    (prin1-to-string (file-name-directory chez-test-script))
                    " (library-directories)))\n(import (cf peer) (cf daily))\n"
                    "(profile-serve '#() '#(#(\"C-c , d\" \"save\")) (daily-commands \"C-c ,\"))"))
          (let ((prior chez-edit--worker) (chez-edit-script invalid))
            (should-error (chez-edit-reload))
            (should (eq prior chez-edit--worker)))
          (save-window-excursion
            (with-temp-buffer
              (switch-to-buffer (current-buffer))
              (buffer-enable-undo)
              (chez-edit-mode 1)
              (execute-kbd-macro (vconcat (kbd "C-c , i") "hello\r"))
              (should (equal "hello" (buffer-string)))))
          (let ((chez-edit-script chez-test-script))
            (chez-edit-reload)
            (should-not (fboundp 'chez-edit-insert-text))
            (should (= old (default-value 'scroll-conservatively)))))
      (delete-file invalid)
      (chez-edit-unload))
    (should-not (fboundp 'chez-edit-duplicate))))

(ert-deftest cf-chez-daily-move-lines ()
  (chez-test-edit "a\r\n中\nbb\nz"
    (should-error (chez-edit-move-up))
    (goto-char 4)
    (set-mark 9)
    (chez-edit-move-up)
    (should (equal (buffer-string) "中\nbb\r\na\nz"))
    (should (equal (list (point) (mark)) '(1 7)))
    (chez-edit-move-down)
    (should (equal (buffer-string) "a\r\n中\nbb\nz"))
    (should (equal (list (point) (mark)) '(4 9)))
    (deactivate-mark)
    (goto-char (point-max))
    (chez-edit-move-up)
    (should (equal (buffer-string) "a\r\n中\nz\nbb"))
    (should (= (point) 7))))

(ert-deftest cf-chez-daily-interactive-identity ()
  (save-window-excursion
    (chez-test-edit "a\nb"
      (switch-to-buffer (current-buffer))
      (let (seen)
        (add-hook 'post-command-hook (lambda () (push this-command seen)) nil t)
        (execute-kbd-macro (kbd "C-c e g 2 RET"))
        (should (= 3 (point)))
        (should (eq (car seen) 'chez-edit-goto-line)))
      (should-error (chez-edit--dispatch "duplicate" [] nil))
      (should (equal (buffer-string) "a\nb")))))

(ert-deftest cf-chez-daily-find-next ()
  (chez-test-edit (concat (make-string 8191 ?x) "中abc中abc")
    (chez-edit-find-next "中abc")
    (should (equal (list (point) (mark)) '(8196 8192)))
    (chez-edit-find-next "中abc")
    (should (equal (list (point) (mark)) '(8200 8196)))
    (chez-edit-find-next "中abc")
    (should (equal (list (point) (mark)) '(8196 8192)))
    (should-error (chez-edit-find-next "absent"))
    (should (equal (list (point) (mark)) '(8196 8192)))))
