;;; remote-tests.el --- Paged reader integration -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(require 'ert)
(require 'cf-emacs-remote)

(defun cf-page-wait ()
  (with-timeout (4 (ert-fail "Page request timed out"))
    (while cf-emacs-remote--pending (accept-process-output nil 0.02)))
  (unless cf-emacs-remote--failure (buffer-string)))

(defmacro cf-page-test (data &rest body)
  (declare (indent 1))
  `(let ((path (make-temp-file "page 中 '$-")) reader)
     (unwind-protect
         (progn
           (let ((coding-system-for-write 'no-conversion))
             (write-region ,data nil path nil 'silent))
           ,@body)
       (when (buffer-live-p reader) (kill-buffer reader))
       (delete-file path))))

(ert-deftest cf-page-boundaries ()
  (should (cf-emacs-capability-p 'paged-file))
  (dolist (split '(1 2 3))
    (let* ((text (concat "\ufeff" (make-string (- 32768 split 3) ?x)
                         "😀中\n\0\r\n" (make-string 32768 ?y) "e\u0301"))
           (bytes (encode-coding-string text 'utf-8-unix)))
      (cf-page-test bytes
        (setq reader (cf-emacs-view-large-file path))
        (with-current-buffer reader
          (should-error (cf-emacs-remote-next) :type 'user-error)
          (let ((first (cf-page-wait)) (proc cf-emacs-remote--process))
            (should (= cf-emacs-remote--size (length bytes)))
            (should-not buffer-file-name)
            (should buffer-read-only)
            (should (eq buffer-undo-list t))
            (should-error (cf-emacs-remote-previous))
            (cf-emacs-remote-goto 2)
            (let ((last (cf-page-wait)))
              (should-error (cf-emacs-remote-next))
              (cf-emacs-remote-previous)
              (should (equal bytes (encode-coding-string
                                    (concat first (cf-page-wait) last) 'utf-8-unix)))
              (should (= cf-emacs-remote--start (- 32768 split)))
              (should (= (char-after (point-min)) ?😀))
              (should-not (buffer-modified-p)))
            (kill-buffer reader)
            (should-not (process-live-p proc))))))))

(defun cf-page-wait-for-change (text)
  ;; No further request or local polling of the file from the editor.
  (with-timeout (6 (ert-fail "No idle file invalidation"))
    (while cf-emacs-remote--process (accept-process-output nil 0.02)))
  (should (string-match-p "changed" cf-emacs-remote--failure))
  (should (equal text (buffer-string)))
  (should-not (buffer-modified-p))
  (should-not cf-emacs-remote--pending))

(ert-deftest cf-page-revalidate ()
  (let ((first (make-string 32768 ?x)))
    (cf-page-test (concat first "tail")
      (setq reader (cf-emacs-view-large-file path))
      (with-current-buffer reader
        (should (equal first (cf-page-wait)))
        (should-not cf-emacs-remote--reused)
        (cf-emacs-remote-next)
        (should (equal "tail" (cf-page-wait)))
        (cf-emacs-remote-previous)
        (should (equal first (cf-page-wait)))
        (should cf-emacs-remote--reused)
        ;; A replacement invalidates the descriptor even on a cache hit.
        (rename-file (make-temp-file "new" nil nil (concat first "changed")) path t)
        (cf-page-wait-for-change first)
        (cf-emacs-remote-refresh)
        (should (equal first (cf-page-wait)))
        (should cf-emacs-remote--reused)
        (should (= cf-emacs-remote--size 32775))
        (cf-emacs-remote-next)
        (should (equal "changed" (cf-page-wait)))
        (should-not cf-emacs-remote--reused)
        (write-region "short" nil path nil 'silent)
        (cf-emacs-remote-refresh)
        (should-not (cf-page-wait))
        (should (equal "changed" (buffer-string)))
        (cf-emacs-remote-refresh t)
        (should (equal "short" (cf-page-wait)))
        (should-not cf-emacs-remote--reused)))))

(ert-deftest cf-page-cache-limit ()
  (cf-page-test (make-string (* 9 32768) ?x)
    (setq reader (cf-emacs-view-large-file path))
    (with-current-buffer reader
      (dotimes (i 9)
        (unless (zerop i) (cf-emacs-remote-next))
        (should (= (length (cf-page-wait)) 32768))
        (should-not cf-emacs-remote--reused))
      (should (= (length cf-emacs-remote--cache) 8))
      (should-not (assq 0 cf-emacs-remote--cache))
      (cf-emacs-remote-goto 0)
      (should (cf-page-wait))
      (should-not cf-emacs-remote--reused))))

(ert-deftest cf-page-digest ()
  (should (equal (internal--page-digest "abc")
                 "6437b3ac38465133ffb63b75273a8db548c558465d79db03fd359c6cd5bd9d85"))
  (should-error (internal--page-digest "😀"))
  (should-error (internal--page-digest (make-string 32772 ?x))))

(ert-deftest cf-page-sparse ()
  (cf-page-test ""
    (let ((coding-system-for-write 'no-conversion)
          (offset (* 512 1024 1024)))
      (write-region "tail" nil path offset 'silent)
      (should (= (+ offset 4) (file-attribute-size (file-attributes path))))
      (let ((before (nth 4 (memory-use-counts))))
        (setq reader (cf-emacs-view-large-file path 16384))
        (with-current-buffer reader
          (should (equal (cf-page-wait) "tail"))
          (should (= cf-emacs-remote--start offset))
          (should (< (- (nth 4 (memory-use-counts)) before) 1000000)))))))

(ert-deftest cf-page-intervening-edit ()
  (cf-page-test "abc"
    (setq reader (cf-emacs-view-large-file path))
    (with-current-buffer reader
      (should (equal (cf-page-wait) "abc"))
      (cf-emacs-remote-goto 0)
      (let ((inhibit-read-only t)) (insert "local"))
      (should-not (cf-page-wait))
      (should (equal (buffer-string) "localabc"))
      (should (buffer-modified-p)))))

(ert-deftest cf-page-idle-watch ()
  (dolist (operation '(overwrite append delete partial))
    (cf-page-test "abc"
      (setq reader (cf-emacs-view-large-file path))
      (with-current-buffer reader
        (should (equal (cf-page-wait) "abc"))
        (pcase operation
          ('overwrite (write-region "xyz" nil path nil 'silent))
          ('append (write-region "xyz" nil path t 'silent))
          ('delete (delete-file path))
          ('partial
           ;; Even a fragmented next request must not block invalidation.
           (internal--process-send-frame cf-emacs-remote--process "P ")
           (accept-process-output nil 0.05)
           (should (process-live-p cf-emacs-remote--process))
           (write-region "x" nil path nil 'silent)))
        (cf-page-wait-for-change "abc")
        (should-error (cf-emacs-remote-goto 0) :type 'user-error)))))

(ert-deftest cf-page-retarget ()
  ;; Only the path changes.  A watch on the old target gets no event.
  (let* ((dir (make-temp-file "page-link" t))
         (link (expand-file-name "link" dir))
         (other (expand-file-name "other" dir)))
    (unwind-protect
        (cf-page-test "abc"
          (write-region "xyz" nil other nil 'silent)
          (make-symbolic-link path link)
          (setq reader (cf-emacs-view-large-file link))
          (with-current-buffer reader
            (should (equal (cf-page-wait) "abc"))
            (make-symbolic-link other link t)
            (cf-page-wait-for-change "abc")
            (cf-emacs-remote-refresh)
            (should (equal (cf-page-wait) "xyz"))
            (should-not cf-emacs-remote--reused)))
      (delete-directory dir t))))

(ert-deftest cf-page-empty-and-invalid ()
  (cf-page-test ""
    (setq reader (cf-emacs-view-large-file path))
    (with-current-buffer reader
      (should (equal "" (cf-page-wait)))
      (cf-emacs-remote-refresh)
      (should (equal "" (cf-page-wait)))
      (should cf-emacs-remote--reused)
      (should-error (cf-emacs-remote-next))))
  (cf-page-test (unibyte-string 255)
    (setq reader (cf-emacs-view-large-file path))
    (with-current-buffer reader
      (should-not (cf-page-wait))
      (should (string-match-p "UTF-8" cf-emacs-remote--failure))))
  (cf-page-test "cancel"
    (setq reader (cf-emacs-view-large-file path))
    (let ((proc (buffer-local-value 'cf-emacs-remote--process reader)))
      (kill-buffer reader)
      (should-not (process-live-p proc)))))

(ert-deftest cf-page-ssh-arguments ()
  ;; Only this stand-in is on exec-path.  No SSH connection is made.
  (let* ((dir (make-temp-file "page-ssh-" t))
         (exec-path (list dir))
         (program (expand-file-name "ssh" dir))
         (process-environment (copy-sequence process-environment)))
    (unwind-protect
        (progn
          (setenv "CF_READER" (expand-file-name "emacs-remote" exec-directory))
          (with-temp-file program
            (insert "#!/bin/sh\n"
                    "test \"$#\" = 10 || exit 42\n"
                    "test \"$*\" = '-T -a -x -oBatchMode=yes -oClearAllForwardings=yes -oStrictHostKeyChecking=yes -- example emacs-remote --stdio' || exit 43\n"
                    "exec \"$CF_READER\" --stdio\n"))
          (set-file-modes program #o700)
          (should (equal (executable-find "ssh") program))
          (should-error (cf-emacs-remote-view "-opt" "/a") :type 'user-error)
          (should-error (cf-emacs-remote-view "bad host" "/a") :type 'user-error)
          (should-error (cf-emacs-remote-view "example" "relative") :type 'user-error)
          (cf-page-test "ok"
            (setq reader (cf-emacs-remote-view "example" path))
            (with-current-buffer reader
              (should (equal (cf-page-wait) "ok"))
              (cf-emacs-remote-refresh)
              (should (equal (cf-page-wait) "ok"))
              (should cf-emacs-remote--reused)
              (write-region "edited" nil path nil 'silent)
              (cf-page-wait-for-change "ok"))))
      (delete-directory dir t))))

(ert-deftest cf-page-bad-reply ()
  (with-temp-buffer
    (setq cf-emacs-remote--pending 0)
    (dolist (bad '("SAME 0 0 0 0\n" "SAME 0 3 0 3\nabc" "bad\n" "ER1 0 3 0 3\nmore" "ER1 0 99999 0 1\na"
                   "ER1 1 1 0 1\na" "ER1 0 5 0 4\n1234"))
      (setq cf-emacs-remote--input "")
      (should-error (cf-emacs-remote--receive bad))
      (should (zerop (buffer-size))))
    (setq cf-emacs-remote--input "")
    (cf-emacs-remote--receive "ER1 0 4 0 4\n")
    (let ((bytes (encode-coding-string "😀" 'utf-8-unix)))
      (cf-emacs-remote--receive (substring bytes 0 1))
      (should (zerop (buffer-size)))
      (cf-emacs-remote--receive (substring bytes 1))
      (should (equal (buffer-string) "😀")))))

;;; remote-tests.el ends here
