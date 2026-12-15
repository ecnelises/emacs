;;; file-async-benchmark.el --- Time one local read -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'cf-emacs-file)

(defun core-benchmark-file-read ()
  "Measure one insertion from the next command-line argument."
  (let ((path (or (pop command-line-args-left) (error "Missing input file")))
        (longest 0.0) result)
    (with-temp-buffer
      (buffer-enable-undo)
      (let* ((start (float-time))
             (process (cf-emacs-insert-file-async path (lambda (r) (setq result r))))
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
              (unless (integerp result) (signal (car result) (cdr result)))
              (unless (= result (buffer-size)) (error "Incorrect insertion size"))
              (let ((end (float-time)))
                (message "%d characters, max filter %.2f ms, sentinel %.2f ms, total %.2f ms"
                         result (* 1000 longest) (* 1000 (- end finish))
                         (* 1000 (- end start)))))
          (when (process-live-p process) (delete-process process)))))))

;;; file-async-benchmark.el ends here
