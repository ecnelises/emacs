;;; process-decoding-tests.el --- Streaming process output -*- lexical-binding: t; -*-

(require 'ert)
(require 'seq)

(defun core-process-check-blocks (coding custom blocks expected)
  (with-temp-buffer
    (insert "[]")
    (goto-char 2)
    (let* ((fast-read-process-output t)
           (jank-profiler-enabled t)
           (old (internal--buffer-snapshot))
           (marker (copy-marker 2))
           (output "")
           (proc (make-process :name "decode" :command '("cat")
                               :buffer (current-buffer) :connection-type 'pipe
                               :coding (cons coding 'no-conversion)
                               :noquery t :sentinel #'ignore
                               :filter (when custom
                                         (lambda (_ s)
                                           (setq output (concat output s)))))))
      (unwind-protect
          (progn
            (set-marker (process-mark proc) 2)
            (jank-profiler-reset)
            (dolist (block blocks)
              ;; Force separate reads even for a partial signature.
              (process-send-string proc block)
              (should (accept-process-output proc 2 nil t)))
            (process-send-eof proc)
            (let ((limit (+ (float-time) 3)))
              (while (and (process-live-p proc) (< (float-time) limit))
                (accept-process-output proc 0.05 nil t)))
            (should (eq 'exit (process-status proc)))
            ;; Raw byte escapes at EOF require the non-Unicode representation.
            (when (or custom (not (seq-some (lambda (c) (> c #x10ffff)) expected)))
              (should (internal--buffer-view-deferred-p)))
            (should (equal "[]" (internal--snapshot-copy-text old)))
            (should (equal expected (if custom output
                                      (buffer-substring 2 (1- (point-max))))))
            (should (= marker (if custom 2 (+ 2 (length expected)))))
            (let* ((events (jank-profiler-events))
                   (decode (seq-find (lambda (e) (eq (aref e 3) 'decode)) events)))
              (should decode)
              (should (seq-some (lambda (e)
                                  (and (eq (aref e 3) 'filter)
                                       (= (aref e 0) (aref decode 1))))
                                events))))
        (delete-process proc)))))

(ert-deftest core-process-split-unicode ()
  (dolist (coding '(utf-8 utf-16le utf-8-dos utf-8-with-signature-dos utf-16le-dos
                    utf-16be-with-signature-dos))
    (dolist (custom '(nil t))
      (ert-info ((format "%s custom=%s" coding custom))
        (let* ((text "a𠀀\uFEFF中\nb")
               (wire (pcase coding
                       ('utf-8 'utf-8-dos)
                       ('utf-16le 'utf-16le-dos)
                       (_ coding)))
               (bytes (encode-coding-string text wire)))
          (core-process-check-blocks
           coding custom (mapcar #'unibyte-string (string-to-list bytes)) text))))))

(ert-deftest core-process-incomplete-eof ()
  (dolist (custom '(nil t))
    (let ((bytes (unibyte-string ?a #xf0 #xa0)))
      (core-process-check-blocks 'utf-8-unix custom
                                 (list (substring bytes 0 2) (substring bytes 2))
                                 (decode-coding-string bytes 'utf-8-unix)))))

(ert-deftest core-process-detected-markers ()
  (dolist (coding '(utf-16 utf-8-auto))
    (let ((bytes (encode-coding-string "a𠀀" (if (eq coding 'utf-16)
                                                 'utf-16le-with-signature
                                               'utf-8-with-signature))))
      (core-process-check-blocks coding nil (list bytes) "a𠀀")
      (dolist (custom '(nil t))
        (core-process-check-blocks coding custom
                                   (mapcar #'unibyte-string (string-to-list bytes))
                                   "a𠀀")))))
