;;; file-async-benchmark.el --- Time one local read -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'cf-emacs-file)

(defun core-benchmark-file-visit ()
  "Measure opening the next command-line argument in a fresh editor."
  (core-benchmark-file-read t))

(defun core-benchmark-file-read (&optional visit)
  "Measure insertion of the next command-line argument, or opening if VISIT."
  (let ((path (or (pop command-line-args-left) (error "Missing input file")))
        (longest 0.0) result)
    (with-temp-buffer
      (buffer-enable-undo)
      (let* ((start (float-time))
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
                (message "%d characters, max filter %.2f ms, sentinel %.2f ms, total %.2f ms"
                         (if visit (buffer-size result) result)
                         (* 1000 longest) (* 1000 (- end finish))
                         (* 1000 (- end start)))))
          (when (process-live-p process) (delete-process process)))))))

;;; file-async-benchmark.el ends here
