;;; process-decoding-tests.el --- Streaming process I/O -*- lexical-binding: t; -*-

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

(ert-deftest core-process-malformed-utf16 ()
  (dolist (custom '(nil t))
    (let ((high (unibyte-string #xd8 0)))
      (dolist (tail (list "" (unibyte-string 0 ?A 0 ?B)))
        (core-process-check-blocks
         'utf-16be-unix custom
         (mapcar #'unibyte-string (string-to-list (concat high tail)))
         (concat (string-to-multibyte high) (if (zerop (length tail)) "" "AB")))))))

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

(ert-deftest core-process-encoded-queue ()
  ;; The timer fires while the first write is blocked.  Replacing the
  ;; source and changing the coding must not alter the queued suffix.
  (dolist (mode '(utf-8-with-signature-dos utf-16be-with-signature-dos
                  utf-16le-mac (utf-8-unix) (utf-16le-mac) (raw-text-dos)))
    (with-temp-buffer
      (let* ((source (current-buffer))
             (coding (if (consp mode) (car mode) mode))
             (raw (when (consp mode) (string-to-multibyte (unibyte-string 128 255))))
             (text (concat raw (make-string 65535 ?\n) "𠀀\0\uFEFF"
                           (make-string 160000 ?漢) "𠀀\n" raw))
             (tail (concat "あ한\n" (make-string 70000 ?😀)))
             (switch (eq coding 'utf-16le-mac))
             (jank-profiler-enabled t)
             chunks timer ran
             (proc (make-process :name "encode" :command '("sh" "-c" "sleep 0.1; cat")
                                 :connection-type 'pipe :noquery t :sentinel #'ignore
                                 :coding (cons 'no-conversion coding)
                                 :filter (lambda (_ s) (push s chunks)))))
        (unwind-protect
            (progn
              (insert "[" text "]")
              (unless raw (internal--buffer-snapshot))
              (narrow-to-region 2 (1- (point-max)))
              (setq timer
                    (run-at-time
                     0 nil
                     (lambda ()
                       (with-current-buffer source
                         (erase-buffer)
                         (insert tail)
                         (garbage-collect)
                         (when switch
                           (set-process-coding-system proc 'no-conversion 'utf-8-dos))
                         (process-send-region proc 1 (point-max))
                         (unless switch
                           (set-process-coding-system proc 'no-conversion 'utf-8-dos))
                         (process-send-string proc "終\n")
                         (setq ran t)))))
              (jank-profiler-reset)
              (process-send-region proc (point-min) (point-max))
              (should ran)
              (should (internal--buffer-view-deferred-p))
              (let ((events (jank-profiler-events)))
                (should (> (seq-count (lambda (e) (eq (aref e 3) 'encode)) events) 2))
                (should-not (seq-some (lambda (e) (eq (aref e 3) 'rope-materialize))
                                      events)))
              (process-send-eof proc)
              (with-timeout (5 (ert-fail "Encoded send timed out"))
                (while (process-live-p proc) (accept-process-output proc 0.05)))
              (should (equal (apply #'concat (nreverse chunks))
                             (concat (encode-coding-string
                                      (if switch text (concat text tail)) coding)
                                     (encode-coding-string
                                      (if switch (concat tail "終\n") "終\n")
                                      'utf-8-dos)))))
          (when timer (cancel-timer timer))
          (delete-process proc))))))
