;;; services-tests.el --- Fork services -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(require 'ert)
(require 'cf-emacs-refactoring)

(defconst cf-test-script
  (expand-file-name "../../tools/chez/trim.ss" (file-name-directory load-file-name)))

(defun cf-test-slow ()
  (interactive)
  (sleep-for 0.003))

(ert-deftest cf-command-jank ()
  (should (cf-emacs-capability-p 'command-jank))
  (should-not (cf-emacs-capability-p 'unknown))
  (command-jank-samples t)
  (let ((command-jank-threshold 1)
        (overriding-terminal-local-map (make-sparse-keymap)))
    (define-key overriding-terminal-local-map "x" #'cf-test-slow)
    (execute-kbd-macro "x" 66)
    (garbage-collect)
    (let ((events (command-jank-samples t)))
      (should (= 64 (length events)))
      (should (eq 'cf-test-slow (caar events)))
      (should (>= (cdar events) 1)))
    (let ((command-jank-threshold 0))
      (execute-kbd-macro "x"))
    (should-not (command-jank-samples))))

(ert-deftest cf-edit-validation ()
  (with-temp-buffer
    (buffer-enable-undo)
    (insert "abcdef")
    (let ((tick (buffer-chars-modified-tick)))
      (dolist (bad '(nil [[0 1 "ok"] [0 2 "overlap"]] [[0 7 "outside"]]
                     [[-1 0 ""]] [[1 1 1]] [[0 1.5 ""]] [[0 1 "x" 2]]))
        (should-error (cf-emacs--apply tick 1 7 bad)))
      (narrow-to-region 2 7)
      (should-error (cf-emacs--apply tick 1 7 []))
      (widen)
      (put-text-property 1 2 'read-only t)
      (should-error (cf-emacs--apply tick 1 7 [[0 1 "x"] [4 5 "y"]])
                    :type 'text-read-only)
      (should (equal (buffer-string) "abcdef")))))

(ert-deftest cf-edit-offsets-and-undo ()
  (with-temp-buffer
    (buffer-enable-undo)
    (insert "A😀中B")
    (narrow-to-region 2 4)
    (cf-emacs--apply (buffer-chars-modified-tick) 2 4 [[0 1 "hi"] [2 2 "!"]])
    (widen)
    (should (equal (buffer-string) "Ahi中!B"))
    (undo-only 1)
    (should (equal (buffer-string) "A😀中B"))))

(ert-deftest cf-chez-round-trip ()
  (skip-unless (cf-emacs-capability-p 'chez-snapshot))
  (dolist (stale '(nil t))
    (with-temp-buffer
      (buffer-enable-undo)
      (insert "😀中  \n#.(error)\t\nlast ")
      (let* ((before (buffer-string))
             result
             (proc (cf-emacs-chez-edit cf-test-script (lambda (r) (setq result r)))))
        (when stale (insert "new"))
        (with-timeout (5 (ert-fail "Timed out"))
          (while (not result) (accept-process-output proc 0.05)))
        (if stale
            (progn
              (should (equal result '(error "Stale buffer snapshot")))
              (should (equal (buffer-string) (concat before "new"))))
          (should (equal result 3))
          (should (equal (buffer-string) "😀中\n#.(error)\nlast"))
          (undo-only 1)
          (should (equal (buffer-string) before)))))))

(ert-deftest cf-chez-swap-during-request ()
  (skip-unless (cf-emacs-capability-p 'chez-snapshot))
  (with-temp-buffer
    (buffer-enable-undo)
    (insert "x")
    (insert "y ")
    (let* ((source (current-buffer))
           result
           (proc (cf-emacs-chez-edit cf-test-script (lambda (r) (setq result r)))))
      (with-temp-buffer
        (buffer-enable-undo)
        (insert "abc")
        (buffer-swap-text source)
        (with-timeout (5 (ert-fail "Timed out"))
          (while (not result) (accept-process-output proc 0.05)))
        (should (equal result '(error "Stale buffer snapshot")))
        (should (equal (with-current-buffer source (buffer-string)) "abc"))))))

(ert-deftest cf-kqueue-watch-lifetime ()
  (skip-unless (featurep 'kqueue))
  (let* ((file (make-temp-file "emacs-kqueue-"))
         (first nil)
         (second nil))
    (unwind-protect
        (progn
          (setq first (kqueue-add-watch file '(write) #'ignore))
          (kqueue-rm-watch first)
          (setq second (kqueue-add-watch file '(write) #'ignore))
          (should-not (equal first second))
          (should-not (kqueue-valid-p first))
          (should-error (kqueue-rm-watch first) :type 'file-notify-error)
          (should (kqueue-valid-p second))
          ;; Bad flags signal after opening the fd.  Keep the other watch.
          (should-error (kqueue-add-watch file '(write . 1) #'ignore)
                        :type 'wrong-type-argument)
          (should (kqueue-valid-p second)))
      (dolist (id (list first second))
        (when (kqueue-valid-p id) (kqueue-rm-watch id)))
      (delete-file file))))

(ert-deftest cf-kqueue-error-cleanup ()
  (skip-unless (and (featurep 'kqueue) (eq system-type 'darwin)))
  (let ((file (make-temp-file "emacs-kqueue-")))
    (unwind-protect
        (let ((before (length (directory-files "/dev/fd"))))
          (dotimes (_ 8)
            (should-error (kqueue-add-watch file '(write . 1) #'ignore)
                          :type 'wrong-type-argument))
          (should (= before (length (directory-files "/dev/fd")))))
      (delete-file file))))

(ert-deftest cf-snapshot-unicode ()
  (dolist (c '(0 #xd7ff #xe000 #x10ffff))
    (should (equal (cf-emacs--unicode-text (string c)) (string c))))
  (dolist (c '(#xd800 #xdfff #x110000 #x3fff80))
    (should-error (cf-emacs--unicode-text (string c)) :type 'user-error)))

(ert-deftest cf-chez-literal-text ()
  (skip-unless (cf-emacs-capability-p 'chez-snapshot))
  (dolist (sample '(("" "" 0)
                    ("\ufeffX \r\n\0 \rZ " "\ufeffX\r\n\0\rZ" 3)
                    ("\ufeff\ufeff😀e\u0301\t" "\ufeff\ufeff😀e\u0301" 1)))
    (with-temp-buffer
      (buffer-enable-undo)
      (insert (car sample))
      (let* (result
             (proc (cf-emacs-chez-edit cf-test-script (lambda (r) (setq result r)))))
        (with-timeout (5 (ert-fail "Timed out"))
          (while (not result) (accept-process-output proc 0.05)))
        (should (equal result (nth 2 sample)))
        (should (equal (buffer-string) (nth 1 sample)))))))

(ert-deftest cf-command-jank-phases ()
  (command-jank-samples t)
  (let ((command-jank-threshold 1)
        (cf-emacs--jank-buffer nil)
        (pre-command-hook (list (lambda () (sleep-for 0.004))))
        (post-command-hook (list (lambda () (garbage-collect) (sleep-for 0.004))))
        (overriding-terminal-local-map (make-sparse-keymap)))
    (define-key overriding-terminal-local-map "x" #'cf-test-slow)
    (execute-kbd-macro "x")
    (pcase-let ((`([,name ,total ,pre ,body ,post ,gcs])
                 (command-jank-samples nil t)))
      (should (eq name 'cf-test-slow))
      (should (equal (command-jank-samples) (list (cons name total))))
      (should (< (abs (- total pre body post)) 0.001))
      (should (and (> pre 0) (> body 0) (> post 0) (> gcs 0))))
    (save-window-excursion
      (unwind-protect
          (progn
            (cf-emacs-jank-report)
            (should (search-forward "cf-test-slow" nil t))
            (command-jank-samples t)
            (revert-buffer nil t)
            (should (search-forward "No samples recorded" nil t)))
        (when (buffer-live-p cf-emacs--jank-buffer)
          (kill-buffer cf-emacs--jank-buffer))))))
