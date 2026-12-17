;;; file-save-tests.el --- Asynchronous save transactions -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'ert)
(require 'ert-x)
(require 'cf-emacs-refactoring)

(defmacro core-with-save-file (&rest body)
  (declare (indent 0))
  `(ert-with-temp-directory dir
     (let* ((path (expand-file-name "用户 文本.txt" dir))
            (make-backup-files nil)
            (create-lockfiles nil)
            (require-final-newline nil)
            (buffer (progn
                      (write-region "old\n" nil path nil 'silent)
                      (find-file-noselect path))))
       (unwind-protect
           (with-current-buffer buffer
             (setq buffer-file-coding-system 'utf-8-unix)
             ,@body)
         (when (buffer-live-p buffer)
           (with-current-buffer buffer (set-buffer-modified-p nil))
           (kill-buffer buffer)))
       (should-not (directory-files dir nil "\\`\\.cf-save-")))))

(defun core-saved-bytes (path)
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally path)
    (buffer-string)))

(defun core-save-result (&optional during)
  (let* (answers
         (p (cf-emacs-save-buffer-async (lambda (result) (push result answers)))))
    (unwind-protect
        (progn
          (should-not answers)
          (when during (funcall during p))
          (with-timeout (8 (ert-fail "Save timed out"))
            (while (not answers) (accept-process-output p 0.05)))
          (should (= 1 (length answers)))
          (car answers))
      (when (process-live-p p) (delete-process p)))))

(ert-deftest core-save-async-roundtrip ()
  (should (cf-emacs-capability-p 'async-file-save))
  (core-with-save-file
    (set-file-modes path #o750)
    (revert-buffer t t)
    (let ((original buffer-file-number)
          (text "\ufeff中😀\r\n\0")
          (make-backup-files t)
          (backup-inhibited nil)
          (backup-directory-alist nil)
          (version-control 'never)
          events)
      (insert text)
      (narrow-to-region 2 4)
      (let ((before-save-hook (list (lambda ()
                                      (push 'before events)
                                      (should-not (buffer-narrowed-p))
                                      (goto-char (point-max))
                                      (insert "!"))))
            (after-save-hook (list (lambda ()
                                     (should-not (buffer-modified-p))
                                     (push 'after events)))))
        (should (eq t (core-save-result))))
      (should (equal events '(after before)))
      (should (buffer-narrowed-p))
      (widen)
      (should (equal (core-saved-bytes (concat path "~")) "old\n"))
      (should (equal (core-saved-bytes path)
                     (encode-coding-string (concat text "old\n!") 'utf-8-unix)))
      (should (= #o750 (file-modes path)))
      (should-not (equal original buffer-file-number))
      (should (equal (file-attribute-file-identifier (file-attributes path))
                     buffer-file-number))
      (should-not (buffer-modified-p))
      (should (verify-visited-file-modtime buffer))
      (erase-buffer)
      (should (eq t (core-save-result)))
      (should (equal "" (core-saved-bytes path)))
      (should-not cf-emacs--saving))))

(ert-deftest core-save-async-event-loop ()
  (core-with-save-file
    (let ((text (make-string 1200000 ?中)) fired)
      (insert text)
      (should (eq t (core-save-result
                     (lambda (p)
                       (should-error (cf-emacs-save-buffer-async) :type 'user-error)
                       (run-at-time 0 nil (lambda () (setq fired (process-live-p p))))
                       (garbage-collect)))))
      (should fired)
      (should (equal (core-saved-bytes path)
                     (encode-coding-string (concat text "old\n") 'utf-8-unix))))))

(ert-deftest core-save-async-after-narrowed-read ()
  (core-with-save-file
    (goto-char (point-max))
    (insert (make-string 100000 ?中) "😀" (make-string 100000 ?a) "\n")
    (let* ((full (cf-emacs-buffer-snapshot))
           (parent (cf-emacs--snapshot-storage full)))
      (narrow-to-region 30 (- (point-max) 40))
      (let ((view (cf-emacs-buffer-snapshot)))
        (should (equal (buffer-string) (cf-emacs-snapshot-text view))))
      (goto-char 80000)
      (insert "文")
      ;; Retain the worker's root before completion can release it to GC.
      (let (saved)
        (should (eq t (core-save-result
                       (lambda (_process)
                         (setq saved (internal--snapshot-root buffer))))))
        (should (buffer-narrowed-p))
        (should-not (buffer-modified-p))
        (widen)
        (should-not (eq parent saved))
        (should (eq saved (cf-emacs--snapshot-storage (cf-emacs-buffer-snapshot))))
        (should (internal--snapshot-local-p saved))
        (should (< (internal--snapshot-copied-bytes saved) 70000))
        (should (equal (core-saved-bytes path)
                       (encode-coding-string (buffer-string) 'utf-8-unix)))))))

(ert-deftest core-save-async-after-narrowed-batch ()
  (dolist (newline '(nil t))
    (core-with-save-file
      (setq-local require-final-newline newline)
      (goto-char (point-max))
      (insert (make-string 100000 ?中) "abc" (make-string 100000 ?😀))
      (cf-emacs-buffer-snapshot)
      (narrow-to-region 100005 100008)
      (cf-emacs-apply-edits (cf-emacs-buffer-snapshot) [[0 1 "文"] [2 3 "!!"]])
      (let ((published (internal--snapshot-root buffer)) saved)
        (should (eq t (core-save-result
                       (lambda (_process)
                         (setq saved (internal--snapshot-root buffer))))))
        (if newline
            (progn
              (should-not (eq published saved))
              (should (internal--snapshot-local-p saved)))
          (should (eq published saved)))
        (should (equal (buffer-string) "文b!!"))
        (widen)
        (should (eq newline (eq (char-before (point-max)) ?\n)))
        (should (equal (core-saved-bytes path)
                       (encode-coding-string (buffer-string) 'utf-8-unix)))))))

(ert-deftest core-save-async-after-indirect-edit ()
  (core-with-save-file
    (let ((view (make-indirect-buffer buffer " *save-view*"))
          (original (cf-emacs-buffer-snapshot))
          updated)
      (unwind-protect
          (with-current-buffer view
            (narrow-to-region 2 4)
            (cf-emacs-apply-edits (cf-emacs-buffer-snapshot) [[0 2 "新😀"]])
            (setq updated (internal--snapshot-root)))
        (kill-buffer view))
      (garbage-collect)
      (should-not (cf-emacs-snapshot-current-p original))
      (should (eq t (core-save-result)))
      (should (eq updated
                  (cf-emacs--snapshot-storage (cf-emacs-buffer-snapshot))))
      (should (equal (core-saved-bytes path)
                     (encode-coding-string "o新😀\n" 'utf-8-unix))))))

(ert-deftest core-save-async-abort ()
  (dolist (action '(edit cancel rename kill readonly coding))
    (core-with-save-file
      (insert (make-string 400000 ?x))
      (let ((result
             (core-save-result
              (lambda (p)
                (pcase action
                  ('edit (insert "keep"))
                  ('cancel (delete-process p))
                  ('rename (setq buffer-file-name (concat path ".other")))
                  ('kill (set-buffer-modified-p nil) (kill-buffer buffer))
                  ('readonly (setq buffer-read-only t))
                  ('coding (setq buffer-file-coding-system 'utf-8-dos)))))))
        (should (consp result))
        (should (equal (core-saved-bytes path) "old\n"))
        (when (buffer-live-p buffer)
          (should (buffer-modified-p))
          (should-not cf-emacs--saving)
          (when (eq action 'edit)
            (should (equal "keep" (buffer-substring (- (point) 4) (point))))))))))

(ert-deftest core-save-async-conflict ()
  (dolist (action '(replace rewrite stage))
    (core-with-save-file
      (insert "new")
      (let* ((time (visited-file-modtime))
             (result
              (core-save-result
               (lambda (p)
                 (let ((sentinel (process-sentinel p)))
                   (set-process-sentinel
                    p (lambda (process event)
                        (pcase action
                          ('replace
                           (let ((other (expand-file-name "other" dir)))
                             (write-region "ext\n" nil other nil 'silent)
                             (set-file-times other time)
                             (rename-file other path t)))
                          ('rewrite
                           (write-region "ext\n" nil path nil 'silent)
                           (set-file-times path time))
                          ('stage
                           (write-region "badold\n" nil
                                         (expand-file-name "data" (nth 2 (process-command p)))
                                         nil 'silent)))
                        (funcall sentinel process event))))))))
        (should (consp result))
        (should (equal (core-saved-bytes path) (if (eq action 'stage) "old\n" "ext\n")))
        (should (buffer-modified-p))
        (should (equal (buffer-string) "newold\n"))))))

(ert-deftest core-save-async-tick-watch ()
  (skip-unless (fboundp 'internal--file-tick-watch))
  (core-with-save-file
    ;; Force a fresh guard without depending on the host's tick rate.
    (let* ((future (time-add (current-time) 1))
           (watch (internal--file-tick-watch path future)))
      (should-not (internal--file-tick-watch path 0))
      (should-not (memq watch '(nil t)))
      (should-not (internal--file-tick-clean-p t))
      (write-region "ext\n" nil path nil 'silent)
      (should-not (internal--file-tick-clean-p watch))
      (should-not (internal--file-tick-clean-p watch))
      ;; Even when the recorded timestamps match, a dirty guard wins.
      (revert-buffer t t)
      (setq files--visited-tick watch)
      (insert "draft")
      (should-error (cf-emacs-save-buffer-async) :type 'user-error)
      (should (equal (core-saved-bytes path) "ext\n")))))

(ert-deftest core-save-async-version-history ()
  (core-with-save-file
    (let ((mtime (visited-file-modtime)))
      (insert "draft")
      (write-region "ext\n" nil path nil 'silent)
      (set-file-times path mtime)
      (should-error (cf-emacs-save-buffer-async) :type 'user-error)
      (should (equal "ext\n" (core-saved-bytes path)))
      (revert-buffer t t)
      (goto-char (point-min))
      (insert "sync ")
      (save-buffer)
      (goto-char (point-min))
      (insert "async ")
      (should (eq t (core-save-result)))
      (should (equal "async sync ext\n" (core-saved-bytes path)))
      (goto-char (point-min))
      (insert "sync ")
      (save-buffer)
      (should-not (buffer-modified-p))
      (should (equal "sync async sync ext\n" (core-saved-bytes path))))))

(ert-deftest core-save-async-visit ()
  (core-with-save-file
    (kill-buffer buffer)
    (setq buffer (core-save-visit-result path))
    (with-current-buffer buffer
      (goto-char (point-max))
      (insert "new")
      (let ((require-final-newline t)
            (after-save-hook (list (lambda () (insert "post-save")))))
        (should (eq t (core-save-result))))
      (should (buffer-modified-p))
      (should (equal (core-saved-bytes path) "old\nnew\n"))
      (should (string-match-p "post-save" (buffer-string))))))

(defmacro core-with-async-backup (&rest body)
  (declare (indent 0))
  `(core-with-save-file
     (let ((make-backup-files t)
           (backup-inhibited nil)
           (backup-directory-alist nil)
           (version-control 'never)
           (backup (concat path "~")))
       (insert "new")
       ,@body)))

(defun core-save-visit-result (path)
  (let* (opened
         (p (cf-emacs-find-file-async path (lambda (r) (setq opened r)))))
    (with-timeout (8 (ert-fail "Visit timed out"))
      (while (not opened) (accept-process-output p 0.05)))
    (should (bufferp opened))
    opened))

(ert-deftest core-save-async-coding-roundtrip ()
  (dolist (coding '(utf-8-unix utf-8-dos utf-8-mac utf-8-with-signature-unix
                    utf-8-with-signature-dos utf-8-with-signature-mac
                    utf-16le-with-signature-unix utf-16le-with-signature-dos
                    utf-16le-with-signature-mac utf-16be-with-signature-unix
                    utf-16be-with-signature-dos utf-16be-with-signature-mac))
    (core-with-save-file
      (kill-buffer buffer)
      (let* ((text (if (eq coding 'utf-8-unix)
                       "mixed\r\nkeep\n中\r" "中\n\0tail\n"))
             (original (encode-coding-string text coding))
             (updated (concat text "😀\n"))
             (make-backup-files t)
             (backup-directory-alist nil)
             (version-control 'never))
        (let ((coding-system-for-write 'no-conversion))
          (write-region original nil path nil 'silent))
        (setq buffer (core-save-visit-result path))
        (with-current-buffer buffer
          (should (eq coding buffer-file-coding-system))
          (should (equal (buffer-string) text))
          (goto-char (point-max))
          (insert "😀\n")
          (let ((backup-inhibited nil))
            (should (eq t (core-save-result))))
          (should (equal (core-saved-bytes (concat path "~")) original))
          (should (equal (core-saved-bytes path) (encode-coding-string updated coding))))
        (kill-buffer buffer)
        (setq buffer (core-save-visit-result path))
        (with-current-buffer buffer
          (should (eq coding buffer-file-coding-system))
          (should (equal updated (buffer-string))))))))

(ert-deftest core-save-async-coding ()
  (dolist (coding '(utf-16le-unix utf-16le-dos utf-16le-mac
                    utf-16be-unix utf-16be-dos utf-16be-mac
                    utf-8-unix utf-8-dos utf-8-mac utf-8-with-signature-unix
                    utf-8-with-signature-dos utf-8-with-signature-mac
                    utf-16le-with-signature-unix utf-16le-with-signature-dos
                    utf-16le-with-signature-mac utf-16be-with-signature-unix
                    utf-16be-with-signature-dos utf-16be-with-signature-mac))
    (core-with-async-backup
      (erase-buffer)
      (insert "\ufeff中😀\0\r\n" (make-string 65536 ?\n)
              (make-string 32769 ?漢) "😀tail\n")
      (setq buffer-file-coding-system coding)
      (should (eq t (core-save-result)))
      (should (eq buffer-file-coding-system coding))
      (should (equal (core-saved-bytes path)
                     (encode-coding-string (buffer-string) coding)))
      (should (equal (core-saved-bytes backup) "old\n"))
      (should (verify-visited-file-modtime buffer))
      (erase-buffer)
      (should (eq t (core-save-result)))
      (should (equal (core-saved-bytes path) (encode-coding-string "" coding))))))

(ert-deftest core-save-async-backup-copy ()
  (core-with-async-backup
    (let ((time (visited-file-modtime)))
      (write-region "prior" nil backup nil 'silent)
      (cl-letf (((symbol-function 'backup-buffer-copy)
                 (lambda (&rest _) (ert-fail "Synchronous backup copy"))))
        (should (eq t (core-save-result
                       (lambda (p)
                         (should (= 6 (length (process-command p))))
                         (should-not buffer-backed-up)
                         (should (equal (core-saved-bytes backup) "prior")))))))
      (should buffer-backed-up)
      (should (equal (core-saved-bytes backup) "old\n"))
      (should (time-equal-p time (file-attribute-modification-time
                                  (file-attributes backup))))
      (insert "again")
      (should (eq t (core-save-result
                     (lambda (p) (should (= 5 (length (process-command p))))))))
      (should (equal (core-saved-bytes backup) "old\n")))))

(ert-deftest core-save-async-backup-conflicts ()
  (dolist (action '(cancel edit appear replace stage))
    (core-with-async-backup
      (unless (eq action 'appear)
        (write-region "prior" nil backup nil 'silent))
      (let ((result
             (core-save-result
              (lambda (p)
                (pcase action
                  ('cancel (delete-process p))
                  ('edit (insert "dirty"))
                  ((or 'appear 'replace) (write-region "external" nil backup nil 'silent))
                  ('stage
                   (let ((sentinel (process-sentinel p)))
                     (set-process-sentinel
                      p (lambda (proc event)
                          (write-region "bad\n" nil
                                        (expand-file-name "data" (nth 4 (process-command proc)))
                                        nil 'silent)
                          (funcall sentinel proc event))))))))))
        (should (consp result))
        (should (buffer-modified-p))
        (should-not buffer-backed-up)
        (should (equal (core-saved-bytes path) "old\n"))
        (should (equal (core-saved-bytes backup)
                       (if (memq action '(appear replace)) "external" "prior")))))))

(ert-deftest core-save-async-worker-size ()
  (core-with-save-file
    (let ((version (cf-emacs--version-header
                    (cf-emacs--file-version (file-attributes path))))
          (coding-system-for-write 'no-conversion))
      (pcase-dolist (`(,size ,status) '(("2" 6) ("4" 6) ("-1" 1) ("3x" 1)
                                       ("18446744073709551616" 1)))
        (let ((stage (cf-emacs--save-stage path)))
          (unwind-protect
              (with-temp-buffer
                (should (= status
                           (call-process-region
                            "abc" nil (cf-emacs--file-writer) nil t nil
                            path (car stage) version (concat "--bytes=" size))))
                (should (zerop (buffer-size))))
            (cf-emacs--clear-save buffer (list stage)))))
      (should (equal (core-saved-bytes path) "old\n")))))

(ert-deftest core-save-async-utf16-invalid-input ()
  (core-with-save-file
    (let ((version (cf-emacs--version-header
                    (cf-emacs--file-version (file-attributes path))))
          (coding-system-for-write 'no-conversion))
      (pcase-dolist (`(,flags ,bytes ,status)
                     `(("11" "x" 1) ("23" "x" 1) ("24" "x" 1) ("08" "x" 1)
                       ("13" ,(unibyte-string #xed #xa0 #x80) 6)
                       ("20" ,(unibyte-string #xf0 #xa0 #x80) 6)))
        (let ((stage (cf-emacs--save-stage path)))
          (unwind-protect
              (with-temp-buffer
                (should (= status
                           (call-process-region
                            bytes nil (cf-emacs--file-writer) nil t nil
                            path (car stage) version (format "--bytes=%d" (length bytes))
                            (concat "--coding=" flags))))
                (should (zerop (buffer-size))))
            (cf-emacs--clear-save buffer (list stage)))))
      (should (equal (core-saved-bytes path) "old\n")))))

(ert-deftest core-save-async-short-stream ()
  (core-with-async-backup
    (insert (make-string 1000000 ?中))
    (write-region "prior" nil backup nil 'silent)
    (setq buffer-file-coding-system 'utf-8-with-signature-dos)
    (let* (worker staged-backup
           (result
            (core-save-result
             (lambda (p)
               (setq worker p)
               (let ((sentinel (process-sentinel p)))
                 (set-process-sentinel
                  p (lambda (proc event)
                      (setq staged-backup
                            (file-exists-p (expand-file-name "data" (nth 4 (process-command p)))))
                      (funcall sentinel proc event))))
               (let ((inhibit-modification-hooks t)) (insert "dirty"))))))
      (should (string-match-p "Buffer changed" (error-message-string result)))
      (should (= (process-exit-status worker) 6))
      (should-not (internal--process-snapshot-sent-p worker))
      (should-not staged-backup)
      (should (equal (core-saved-bytes path) "old\n"))
      (should (equal (core-saved-bytes backup) "prior"))
      (should (buffer-modified-p))
      (should-not buffer-backed-up))))

(ert-deftest core-save-async-cancel-command ()
  (core-with-async-backup
    (let* ((other (make-indirect-buffer buffer " *save-view*"))
           (before-save-hook (list (lambda () (insert "prepared"))))
           answers
           (p (cf-emacs-save-buffer-async (lambda (result) (push result answers))))
           (old-sentinel (process-sentinel p)))
      (unwind-protect
          (progn
            (with-temp-buffer
              (should-error (cf-emacs-cancel-file-save) :type 'user-error))
            (with-current-buffer other (call-interactively #'cf-emacs-cancel-file-save))
            (should (string-match-p "cancelled" (error-message-string (car answers))))
            (should-error (cf-emacs-cancel-file-save) :type 'user-error)
            (should (buffer-modified-p))
            (should (string-search "prepared" (buffer-string)))
            (should (equal (core-saved-bytes path) "old\n"))
            (should-not (file-exists-p backup))
            (should-not (directory-files dir nil "\\`\\.cf-save-"))
            (let ((before-save-hook nil))
              (should (eq t (core-save-result
                             (lambda (next)
                               (funcall old-sentinel p "late notification")
                               (should (eq cf-emacs--saving next)))))))
            (should (= (length answers) 1))
            (should (equal (core-saved-bytes backup) "old\n"))
            (should (equal (core-saved-bytes path) (buffer-string))))
        (when (process-live-p p) (delete-process p))
        (kill-buffer other)))))

(ert-deftest core-save-async-backup-versions ()
  (core-with-async-backup
    (let* ((version-control t)
           (backup-directory-alist '(("." . "versions")))
           (kept-old-versions 0)
           (kept-new-versions 1)
           (delete-old-versions t)
           (first (car (find-backup-file-name path)))
           (second (progn (write-region "first" nil first nil 'silent)
                          (car (find-backup-file-name path))))
           (third (progn (write-region "second" nil second nil 'silent)
                         (car (find-backup-file-name path)))))
      (should (consp (core-save-result #'delete-process)))
      (should (file-exists-p first))
      (should (file-exists-p second))
      (should-not (file-exists-p third))
      (should (eq t (core-save-result
                     (lambda (_) (write-region "changed" nil second nil 'silent)))))
      (should-not (file-exists-p first))
      (should (equal (core-saved-bytes second) "changed"))
      (should (equal (core-saved-bytes third) "old\n"))
      (should-not (directory-files (file-name-directory third) nil "\\`\\.cf-save-")))))

(ert-deftest core-save-async-backup-link ()
  (core-with-async-backup
    (make-symbolic-link path backup)
    (should-error (cf-emacs-save-buffer-async) :type 'user-error)
    (should (file-symlink-p backup))
    (should (equal (core-saved-bytes path) "old\n"))
    (should-not cf-emacs--saving)))

(ert-deftest core-save-async-guards ()
  (core-with-save-file
    (should-error (cf-emacs-save-buffer-async) :type 'user-error)
    (insert "new")
    (let ((write-contents-functions '(ignore)))
      (should-error (cf-emacs-save-buffer-async) :type 'user-error))
    (let ((before-save-hook (list (lambda () (error "Stop save")))))
      (should-error (cf-emacs-save-buffer-async)))
    (should-not cf-emacs--saving)
    (add-name-to-file path (expand-file-name "alias" dir))
    (should-error (cf-emacs-save-buffer-async) :type 'user-error)
    (should (equal (core-saved-bytes path) "old\n"))))

;;; file-save-tests.el ends here
