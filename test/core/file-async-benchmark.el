;;; file-async-benchmark.el --- Time local reads and saves -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'cf-emacs-file)
(declare-function cf-emacs-save-buffer-async "cf-emacs-save" (&optional callback))

(defun core-benchmark-file-visit ()
  "Measure opening the next command-line argument in a fresh editor."
  (core-benchmark-file-read t))

(defun core-benchmark-file-read (&optional visit)
  "Measure insertion of the next command-line argument, or opening if VISIT."
  (let ((path (or (pop command-line-args-left) (error "Missing input file")))
        (longest 0.0) result)
    (with-temp-buffer
      (buffer-enable-undo)
      (let* ((collections gcs-done)
             (gc-time gc-elapsed)
             (start (float-time))
             (process (funcall (if visit #'cf-emacs-find-file-async
                                 #'cf-emacs-insert-file-async)
                               path (lambda (r) (setq result r))))
             (filter (process-filter process))
             (sentinel (process-sentinel process))
             finish)
        (unwind-protect
            (progn
              (set-process-filter
               process (lambda (p text)
                         (let ((before (float-time)))
                           (funcall filter p text)
                           (setq longest (max longest (- (float-time) before))))))
              (set-process-sentinel
               process (lambda (p event)
                         (setq finish (float-time))
                         (funcall sentinel p event)))
              (while (not result) (accept-process-output process 0.05))
              (when (consp result) (signal (car result) (cdr result)))
              (unless (if visit (and (buffer-live-p result)
                                     (not (buffer-modified-p result)))
                        (= result (buffer-size)))
                (error "Unexpected read result"))
              (let ((end (float-time)))
                (message (concat "%d characters, max filter %.2f ms, sentinel %.2f ms, "
                                 "total %.2f ms, %d collections (%.2f ms)")
                         (if visit (buffer-size result) result)
                         (* 1000 longest) (* 1000 (- end finish))
                         (* 1000 (- end start)) (- gcs-done collections)
                         (* 1000 (- gc-elapsed gc-time)))))
          (when (process-live-p process) (delete-process process)))))))

(defun core-benchmark-file-replace (mib async)
  "Measure a one-character replacement in MIB MiB, using ASYNC or sync.
Report median elapsed and GC times and largest interval between 1 ms timer calls."
  (let* ((line (concat (make-string 252 ?a) "漢\n"))
         (block (apply #'concat (make-list 4096 line)))
         (path (make-temp-file "cf-replace-"))
         (coding-system-for-write 'utf-8-dos)
         (coding-system-for-read 'utf-8-dos)
         elapsed gaps collections pauses)
    (unwind-protect
        (with-temp-buffer
          (dotimes (_ mib) (write-region block nil path t 'silent))
          (insert-file-contents path)
          (buffer-enable-undo)
          (let ((at (1+ (/ (buffer-size) 2))))
            (dotimes (_ 3)
              (subst-char-in-region at (1+ at) ?a ?b)
              (garbage-collect)
              (let* ((gcs gcs-done) (gc-time gc-elapsed)
                     (start (float-time)) (last start) (longest 0.0)
                     (sample (lambda ()
                               (let ((now (float-time)))
                                 (setq longest (max longest (- now last)) last now))))
                     (timer (run-at-time 0.001 0.001 sample))
                     result process)
                (unwind-protect
                    (progn
                      (if async
                          (progn
                            (setq process (cf-emacs-replace-from-file-async
                                           path (lambda (r) (setq result r))))
                            (while (not result) (accept-process-output process 0.05)))
                        (setq result (cadr (insert-file-contents path nil nil nil t))))
                      (funcall sample)
                      (push (* 1000 (- last start)) elapsed)
                      (push (* 1000 longest) gaps)
                      (push (- gcs-done gcs) collections)
                      (push (* 1000 (- gc-elapsed gc-time)) pauses)
                      (unless (and (equal result 1) (= (char-after at) ?a)
                                   (= (buffer-size) (* mib (length block))))
                        (error "Invalid replacement %S" result)))
                  (cancel-timer timer)
                  (when (and process (process-live-p process)) (delete-process process)))))))
      (delete-file path))
    (princ (format "%d MiB %s median %.3f ms, worst gap %.3f ms, GC %d / %.3f ms\n"
                   mib (if async "async" "sync") (nth 1 (sort elapsed #'<))
                   (apply #'max gaps) (nth 1 (sort collections #'<))
                   (nth 1 (sort pauses #'<))))))

(defun core-benchmark-file-backup ()
  "Measure the first save of a small replacement for a 32 MiB file."
  (require 'cf-emacs-save)
  (let* ((dir (make-temp-file "cf-backup-test-" t))
         (path (expand-file-name "input.txt" dir))
         (backup (concat path "~"))
         (version-control 'never) (backup-directory-alist nil)
         (make-backup-files t) (create-lockfiles nil)
         (large-file-warning-threshold nil)
         (size (* 32 1024 1024))
         buffer process result)
    (unwind-protect
        (progn
          (write-region (make-string size ?a) nil path nil 'silent)
          (setq buffer (find-file-noselect path))
          (with-current-buffer buffer
            (setq backup-inhibited nil)
            (erase-buffer)
            (insert "new\n")
            (garbage-collect)
            (let ((start (float-time)) launch end)
              (setq process (cf-emacs-save-buffer-async (lambda (r) (setq result r)))
                    launch (float-time))
              (with-timeout (30 (error "Save timed out"))
                (while (not result) (accept-process-output process 0.05)))
              (setq end (float-time))
              (unless (eq result t) (signal (car result) (cdr result)))
              (unless (and (= size (file-attribute-size (file-attributes backup)))
                           (= 4 (file-attribute-size (file-attributes path))))
                (error "Unexpected file sizes"))
              (message "32 MiB backup, launch %.2f ms, total %.2f ms"
                       (* 1000 (- launch start)) (* 1000 (- end start))))))
      (when (and process (process-live-p process)) (delete-process process))
      (when (buffer-live-p buffer)
        (with-current-buffer buffer (set-buffer-modified-p nil))
        (kill-buffer buffer))
      (delete-file backup)
      (delete-file path)
      (delete-directory dir))))

;;; file-async-benchmark.el ends here
