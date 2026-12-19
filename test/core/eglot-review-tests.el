;;; eglot-review-tests.el --- LSP proposal checks -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(require 'ert)
(require 'cf-emacs-eglot)

(defun cf-test-format-edit (start end text)
  (list :range (list :start (list :line 0 :character start)
                     :end (list :line 0 :character end))
        :newText text))

(ert-deftest cf-eglot-review-positions ()
  (pcase-dolist (`(,encoding ,a ,b) '((utf-8 3 7) (utf-16 1 3) (utf-32 1 2)))
    (with-temp-buffer
      (buffer-enable-undo)
      (insert "中😀z\n")
      (let* ((s (cf-emacs-buffer-snapshot))
             (edit (cf-test-format-edit a b "ok"))
             (review (cf-emacs-eglot--review
                      s encoding (vector edit (cf-test-format-edit 0 0 "a")
                                         (cf-test-format-edit 0 0 "b")))))
        (unwind-protect
            (progn
              (should (equal (buffer-string) "中😀z\n"))
              (should-error (cf-emacs-eglot--review s encoding (vector edit edit)))
              (should-error (cf-emacs-eglot--review
                             s encoding (vector (cf-test-format-edit 0 (+ b 2) ""))))
              (unless (eq encoding 'utf-32)
                (should-error (cf-emacs-eglot--review
                               s encoding (vector (cf-test-format-edit a (1- b) "")))))
              (with-current-buffer review (cf-emacs-review-apply))
              (should (equal (buffer-string) "ab中okz\n"))
              (undo-only 1)
              (should (equal (buffer-string) "中😀z\n"))
              (should-error (cf-emacs-eglot--review s encoding (vector edit))))
          (when (buffer-live-p review) (kill-buffer review)))))))

(ert-deftest cf-eglot-review-late-response ()
  (with-temp-buffer
    (insert "😀z")
    (let ((eglot--docver 1) (server 'one) reply synced displayed)
      (cl-letf (((symbol-function 'eglot--current-server-or-lose) (lambda () server))
                ((symbol-function 'eglot-current-server) (lambda () server))
                ((symbol-function 'eglot-server-capable-or-lose) #'ignore)
                ((symbol-function 'eglot--TextDocumentIdentifier) (lambda () '(:uri "test")))
                ((symbol-function 'eglot--signal-textDocument/didChange)
                 (lambda () (setq synced t)))
                ((symbol-function 'display-buffer) (lambda (b &rest _) (setq displayed b)))
                ((symbol-function 'jsonrpc-async-request)
                 (lambda (_ method params &rest args)
                   (should synced)
                   (should (eq method :textDocument/rangeFormatting))
                   (should (equal (plist-get params :range)
                                  '(:start (:line 0 :character 0)
                                    :end (:line 0 :character 2))))
                   (setq reply (plist-get args :success-fn)))))
        (eglot-format-review 1 2)
        (let ((edits (vector (cf-test-format-edit 0 2 "y"))))
          (setq server 'two)
          (funcall reply edits)
          (should-not displayed)
          (setq server 'one)
          (cl-incf eglot--docver)
          (funcall reply edits)
          (should-not displayed)
          (cl-decf eglot--docver)
          (insert "!")
          (funcall reply edits)
          (should-not displayed)
          (should (equal (buffer-string) "😀z!")))
        (insert "\r")
        (should-error (eglot-format-review) :type 'user-error)
        (delete-char -1)
        (narrow-to-region 1 2)
        (should-error (eglot-format-review) :type 'user-error)))))

(ert-deftest cf-eglot-review-clangd ()
  (skip-unless (executable-find "clangd"))
  (let* ((project-dir (file-name-as-directory (make-temp-file "cf-format-" t)))
         (default-directory project-dir)
         (file (expand-file-name "sample.c"))
         ;; A numeric sync interval can return on unrelated process
         ;; output.  Wait for initialize itself, with the same deadline.
         (eglot-sync-connect t)
         (eglot-connect-timeout 8)
         (eglot-server-programs '((c-mode . ("clangd" "--background-index=false"
                                             "--clang-tidy=false"))))
         source server review)
    (unwind-protect
        (progn
          (with-temp-file file (insert "int main(){return 0;}\n"))
          (setq source (find-file-noselect file))
          (with-current-buffer source
            (c-mode)
            (apply #'eglot (eglot--guess-contact))
            (setq server (eglot-current-server))
            (should server)
            (goto-char (point-min))
            (insert "/* 中😀 */ ")
            (undo-boundary)
            (let ((before (buffer-string)))
              (eglot-format-review)
              (with-timeout (8 (ert-fail "No clangd formatting review"))
                (while (not (setq review (get-buffer "*Review sample.c*")))
                  (accept-process-output nil 0.02)))
              (should (equal before (buffer-string)))
              (when (display-graphic-p)
                (should (get-buffer-window review t)))
              (with-current-buffer review (cf-emacs-review-apply))
              (should (string-match-p "main() {" (buffer-string)))
              (undo-only 1)
              (should (equal before (buffer-string))))))
      (when server (eglot-shutdown server))
      (when (buffer-live-p review) (kill-buffer review))
      (when (buffer-live-p source)
        (with-current-buffer source (set-buffer-modified-p nil))
        (kill-buffer source))
      (delete-directory project-dir t))))

(require 'cf-emacs-rename)

(defun cf-test-rename-doc (name)
  (buffer-enable-undo)
  (insert "old😀")
  (setq-local buffer-file-name (expand-file-name name temporary-file-directory)
              eglot--docver 3
              eglot--TextDocumentIdentifier-cache
              (cons name (list :uri (concat "file:///" name))))
  (cf-emacs-rename--capture))

(defmacro cf-test-with-rename-buffer (&rest body)
  "Discard the simulated file association before killing the test buffer."
  (declare (indent 0))
  ;; Unlike with-temp-buffer, enable kill-buffer-hook for group cleanup.
  `(let ((target (generate-new-buffer " *rename target*")))
     (unwind-protect (with-current-buffer target ,@body)
       (when (buffer-live-p target)
         (with-current-buffer target (setq buffer-file-name nil))
         (kill-buffer target)))))

(ert-deftest cf-eglot-rename-workspace ()
  (save-window-excursion
    (cf-test-with-rename-buffer
      (let* ((one (cf-test-rename-doc "one"))
             (first (current-buffer)))
        (cf-test-with-rename-buffer
          (let* ((two (cf-test-rename-doc "two"))
                 (second (current-buffer))
                 (docs (make-hash-table :test #'equal))
                 (edits (vector (cf-test-format-edit 0 3 "new")))
                 (reply (list :changes (list :file:///one edits :file:///two edits)))
                 (versions (list :documentChanges
                                 (vector (list :textDocument '(:uri "file:///one" :version 3)
                                               :edits edits))))
                 review detail)
            (puthash "file:///one" one docs)
            (puthash "file:///two" two docs)
            (cl-letf (((symbol-function 'eglot-current-server) (lambda () 'server)))
              (should (= 1 (length (cf-emacs-rename--prepare 'server docs versions))))
              (should-error (cf-emacs-rename--prepare
                             'server docs (list :documentChanges
                                                (vector (list :textDocument
                                                              '(:uri "file:///one" :version 2)
                                                              :edits edits)))))
              (should-error (cf-emacs-rename--prepare 'other docs reply))
              (should-error (cf-emacs-rename--prepare
                             'server docs (list :changes (list :file:///missing edits))))
              (should-error (cf-emacs-rename--prepare
                             'server docs '(:documentChanges [(:kind "delete")])))
              (let ((eglot--docver 4))
                (should-error (cf-emacs-rename--prepare 'server docs reply)))
              (unwind-protect
                  (progn
                    (setq review (cf-emacs-rename--open
                                  'server (cf-emacs-rename--prepare 'server docs reply) "new"))
                    (switch-to-buffer review)
                    (execute-kbd-macro (kbd "RET"))
                    (setq detail (current-buffer))
                    (should (derived-mode-p 'cf-emacs-review-mode))
                    (should-error (cf-emacs-review-toggle) :type 'user-error)
                    (should-error (cf-emacs-review-apply) :type 'user-error)
                    (execute-kbd-macro "q")
                    (should (eq review (current-buffer)))
                    (cf-emacs-rename-apply)
                    (dolist (buf (list first second))
                      (with-current-buffer buf
                        (should (equal (buffer-string) "new😀"))
                        (undo-only 1)
                        (should (equal (buffer-string) "old😀")))))
                (when (buffer-live-p detail) (kill-buffer detail))
                (when (buffer-live-p review) (kill-buffer review))))))))))

(ert-deftest cf-eglot-rename-rollback ()
  (dolist (failure '(stale read-only hook nested))
    (cf-test-with-rename-buffer
      (let* ((one (cf-test-rename-doc "first"))
             (first (current-buffer))
             (undo buffer-undo-list)
             (snapshot (cf-emacs-buffer-snapshot)))
        (cf-test-with-rename-buffer
          (let* ((two (cf-test-rename-doc "second"))
                 (docs (make-hash-table :test #'equal))
                 (edits (vector (cf-test-format-edit 0 3 "new")))
                 (reply (list :changes (list :file:///first edits :file:///second edits)))
                 reached)
            (puthash "file:///first" one docs)
            (puthash "file:///second" two docs)
            (cl-letf (((symbol-function 'eglot-current-server) (lambda () 'server)))
              (let ((review (cf-emacs-rename--open
                             'server (cf-emacs-rename--prepare 'server docs reply) "new")))
                (unwind-protect
                    (progn
                      (pcase failure
                        ('stale (insert "!"))
                        ('read-only (setq buffer-read-only t))
                        ('nested
                         (with-current-buffer first
                           (add-hook 'before-change-functions
                                     (lambda (&rest _)
                                       (setq reached t)
                                       (cf-emacs-apply-edits snapshot [[0 1 "x"]])) nil t)))
                        ('hook
                         (add-hook 'before-change-functions
                                   (lambda (&rest _)
                                     (setq reached (with-current-buffer first (buffer-string)))
                                     (error "Stop second edit")) nil t)))
                      (with-current-buffer review (should-error (cf-emacs-rename-apply)))
                      (when (eq failure 'hook)
                        (should (equal reached "new😀"))
                        (should (eq eglot--recent-changes :emacs-messup)))
                      (when (eq failure 'nested) (should reached))
                      (should (equal (buffer-string) (if (eq failure 'stale) "old😀!" "old😀")))
                      (with-current-buffer first
                        (should (equal (buffer-string) "old😀"))
                        (should (eq undo buffer-undo-list))))
                  (when (buffer-live-p review) (kill-buffer review)))))))))))

(ert-deftest cf-eglot-rename-undo ()
  (dolist (scenario '(success workspace stale local-undo disconnected closed silent hook superseded))
    (cf-test-with-rename-buffer
      (let ((first (current-buffer))
            (one (cf-test-rename-doc "one")))
        (cf-test-with-rename-buffer
          (let* ((second (current-buffer))
                 (two (cf-test-rename-doc "two"))
                 (docs (make-hash-table :test #'equal))
                 ;; Two insertions at the same offset, two adjacent
                 ;; deletions, then a replacement with a length change.
                 (edits (vector (cf-test-format-edit 0 0 "中")
                                (cf-test-format-edit 0 0 "😀")
                                (cf-test-format-edit 0 1 "")
                                (cf-test-format-edit 1 2 "")
                                (cf-test-format-edit 2 3 "long")))
                 (reply (list :changes (list :file:///one edits :file:///two edits)))
                 (changed "中😀long😀"))
            (puthash "file:///one" one docs)
            (puthash "file:///two" two docs)
            (cl-letf (((symbol-function 'eglot-current-server) (lambda () 'server)))
              (with-current-buffer
                  (cf-emacs-rename--open
                   'server (cf-emacs-rename--prepare 'server docs reply) "long")
                (cf-emacs-rename-apply))
              (should (equal changed (buffer-string)))
              (should (eq cf-emacs-workspace--history
                          (buffer-local-value 'cf-emacs-workspace--history first)))
              (pcase scenario
                ('workspace
                 (let ((eglot--docver 9))
                   (with-current-buffer first
                     (should-error (cf-emacs-workspace-undo) :type 'user-error)))
                 (should (= 2 (cf-emacs-workspace-undo)))
                 (should (equal "old😀" (with-current-buffer first (buffer-string))))
                 (should (equal "old😀" (buffer-string))))
                ('success
                 (let ((buffer-read-only t))
                   (with-current-buffer first (should-error (eglot-rename-undo))))
                 (should (equal changed (buffer-string)))
                 (eglot-rename-undo)
                 (dolist (buf (list first second))
                   (with-current-buffer buf
                     (should (equal "old😀" (buffer-string)))
                     (should-error (eglot-rename-undo) :type 'user-error)
                     (undo-only 1)
                     (should (equal changed (buffer-string))))))
                ('closed
                 (with-current-buffer first
                   (setq buffer-file-name nil)
                   (kill-buffer first))
                 (should-not cf-emacs-workspace--history)
                 (should (equal changed (buffer-string))))
                ('silent
                 (let ((inhibit-modification-hooks t)) (insert "!"))
                 (should cf-emacs-workspace--history)
                 (with-current-buffer first
                   (should-error (eglot-rename-undo) :type 'user-error)
                   (should (equal changed (buffer-string)))))
                ('disconnected
                 (run-hooks 'eglot-managed-mode-hook)
                 (should-not cf-emacs-workspace--history)
                 (should-not (buffer-local-value 'cf-emacs-workspace--history first)))
                ((or 'stale 'local-undo)
                 (if (eq scenario 'stale) (insert "!") (undo-only 1))
                 (with-current-buffer first
                   (should-not cf-emacs-workspace--history)
                   (should-error (eglot-rename-undo) :type 'user-error)
                   (should (equal changed (buffer-string))))
                 (should (equal (if (eq scenario 'stale) (concat changed "!") "old😀")
                                (buffer-string))))
                ('hook
                 (let* (seen
                        (fail (lambda (&rest _)
                                (setq seen (with-current-buffer first (buffer-string)))
                                (error "Cannot undo second buffer"))))
                   (add-hook 'before-change-functions fail nil t)
                   (should-error (eglot-rename-undo))
                   (remove-hook 'before-change-functions fail t)
                   (should (equal seen "old😀"))
                   (should (equal changed (buffer-string)))
                   (should (equal changed (with-current-buffer first (buffer-string))))
                   (should (= 2 (eglot-rename-undo)))
                   (should (equal "old😀" (buffer-string)))))
                ('superseded
                 (puthash "file:///two" (cf-emacs-rename--capture) docs)
                 (with-current-buffer
                     (cf-emacs-rename--open
                      'server (cf-emacs-rename--prepare
                               'server docs (list :changes
                                                  (list :file:///two
                                                        (vector (cf-test-format-edit 0 1 "Z")))))
                      "Z")
                   (cf-emacs-rename-apply))
                 (with-current-buffer first
                   (should-not cf-emacs-workspace--history))
                 (eglot-rename-undo)
                 (should (equal changed (buffer-string))))))))))))
