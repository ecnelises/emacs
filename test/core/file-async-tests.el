;;; file-async-tests.el --- Local file worker integration -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'ert)
(require 'cf-emacs-refactoring)

(defmacro core-with-read-file (bytes &rest body)
  (declare (indent 1))
  `(let ((path (make-temp-file "cf 中 文-" nil ".txt")))
     (unwind-protect
         (progn
           (let ((coding-system-for-write 'no-conversion))
             (write-region ,bytes nil path nil 'silent))
           (with-temp-buffer
             (buffer-enable-undo)
             ,@body))
       (delete-file path))))

(defun core-read-result (path &optional during visit)
  "Launch a read, run DURING before yielding, and check single delivery."
  (let* (answers
         (process (funcall (pcase visit
                             ('snapshot #'cf-emacs-file-snapshot-async)
                             ('replace #'cf-emacs-replace-from-file-async)
                             ('nil #'cf-emacs-insert-file-async)
                             (_ #'cf-emacs-find-file-async))
                           path (lambda (r) (push r answers)))))
    (unwind-protect
        (progn
          (should-not answers)
          (when during (funcall during process))
          (with-timeout (8 (ert-fail "File read timed out"))
            (while (not answers) (accept-process-output process 0.05)))
          (should (= 1 (length answers)))
          (should-not (process-live-p process))
          (car answers))
      (when (process-live-p process) (delete-process process)))))

(ert-deftest core-file-async-snapshot ()
  (dolist (text (list "" (concat (make-string 1048573 ?x) "中😀\n尾")))
    (core-with-read-file (encode-coding-string text 'utf-8-with-signature-dos)
      (let ((snap (core-read-result path nil 'snapshot)))
        (should (cf-emacs--snapshot-p snap))
        (should-not (cf-emacs--snapshot-buffer snap))
        (should-not (find-buffer-visiting path))
        (write-region "new" nil path nil 'silent)
        (garbage-collect)
        (should (equal text (cf-emacs-snapshot-text snap)))
        (should (equal (if (zerop (length text)) "" "尾")
                       (cf-emacs-snapshot-line-text
                        snap (1- (cf-emacs-snapshot-line-count snap)))))
        (should (zerop (buffer-size))))))
  (core-with-read-file (unibyte-string 255)
    (should (string-match-p "invalid UTF-8"
                            (error-message-string (core-read-result path nil 'snapshot)))))
  (core-with-read-file "content"
    (should (string-match-p
             "cancelled" (error-message-string
                          (core-read-result path #'cf-emacs-cancel-file-read 'snapshot))))))

(ert-deftest core-file-async-utf16-blocks ()
  ;; Split a pair at a 4 KiB input refill and CRLF at a 64 KiB
  ;; decoded block.  The long Han run expands past the disk size.
  (let* ((head (concat (make-string 2047 ?a) "𠀀" (make-string 63484 ?b)))
         (tail (concat (make-string 360000 ?漢) "😀\n"))
         (text (concat head "\n" tail)))
    (dolist (coding '(utf-16be-with-signature-dos utf-16le-with-signature-dos))
      (core-with-read-file (encode-coding-string text coding)
        (let ((snap (core-read-result path nil 'snapshot)))
          (should (cf-emacs--snapshot-p snap))
          (should (equal text (cf-emacs-snapshot-text snap))))
        (insert "[" head "x" tail "]")
        (narrow-to-region 2 (1- (point-max)))
        (let ((root (internal--buffer-snapshot)))
          (should (= 1 (core-read-result path nil 'replace)))
          (should (equal text (buffer-string)))
          (should (internal--buffer-view-deferred-p))
          (undo-only 1)
          (should (equal (internal--snapshot-copy-text root) (buffer-string))))))))

(ert-deftest core-file-async-invalid-utf16 ()
  (dolist (bytes (list (unibyte-string #xff #xfe 1)
                       (unibyte-string #xfe #xff #xdc 0)
                       (unibyte-string #xff #xfe 0 #xd8 65 0)
                       (concat (encode-coding-string (make-string 65536 ?a)
                                                     'utf-16be-with-signature)
                               (unibyte-string #xd8 0))))
    (core-with-read-file bytes
      (insert "unchanged")
      (dolist (visit '(replace snapshot t))
        (let ((err (core-read-result path nil visit)))
          (should (string-match-p "invalid UTF-16" (error-message-string err)))
          (should-not (find-buffer-visiting path))
          (should (equal (buffer-string) "unchanged"))))
      ;; Literal insertion still takes only UTF-8 and preserves signatures.
      (should (string-match-p "invalid UTF-8"
                              (error-message-string (core-read-result path)))))))

(ert-deftest core-file-async-insert ()
  (should (cf-emacs-capability-p 'async-file-insert))
  (let ((text (concat "\ufeff" (make-string 65532 ?a) "😀中\0\r\n\r\ne\u0301")))
    (core-with-read-file (encode-coding-string text 'utf-8-unix)
      (insert "<ab>")
      (cf-emacs-buffer-snapshot)
      (narrow-to-region 2 4)
      (goto-char 3)
      (should (= (length text)
                 (core-read-result path (lambda (_)
                                          (goto-char (point-min))
                                          (garbage-collect)))))
      (should (= (point) (point-min)))
      (widen)
      (should (equal (buffer-string) (concat "<a" text "b>")))
      (should (equal (internal--snapshot-copy-text
                      (internal--snapshot-root))
                     (buffer-string)))
      (undo-only 1)
      (should (equal (buffer-string) "<ab>")))))

(ert-deftest core-file-async-replace ()
  (should (cf-emacs-capability-p 'async-file-replace))
  (let* ((head (concat (make-string 350000 ?漢) "\n"))
         (tail (concat "か\u3099" (make-string 300000 ?🦊)))
         (new (concat head "𠀁\n" tail))
         (old (concat "前" head "𠀀" tail "後")))
    (core-with-read-file (encode-coding-string new 'utf-8-with-signature-dos)
      (insert old)
      (narrow-to-region 2 (1- (point-max)))
      (let ((mark (copy-marker (- (point-max) 10)))
            (root (internal--buffer-snapshot))
            (coding buffer-file-coding-system))
        (should (= 2 (core-read-result path (lambda (_) (garbage-collect)) 'replace)))
        (should (= mark (- (point-max) 10)))
        (should (eq coding buffer-file-coding-system))
        (should-not buffer-file-name)
        (should (internal--buffer-view-deferred-p))
        (should (equal new (buffer-string)))
        (let ((tick (buffer-chars-modified-tick)))
          (should (= 0 (core-read-result path nil 'replace)))
          (should (= tick (buffer-chars-modified-tick))))
        (should (equal (internal--snapshot-copy-text root) (substring old 1 -1)))
        (widen)
        (undo-only 1)
        (should (equal old (buffer-string)))))))

(ert-deftest core-file-async-replace-overlap ()
  (dolist (case '(("" "" 0) ("abc" "" 0) ("" "😀" 1) ("ab" "a" 0)
                  ("aaaa" "aaaaaa" 2) ("aaaaaa" "aa" 0) ("😀a" "😸a" 1)
                  ("𠀀前" "𠀁前" 1) ("A中A" "a中a" 3)))
    (pcase-let ((`(,old ,new ,count) case))
      (core-with-read-file (encode-coding-string new 'utf-8-unix)
        (insert old)
        (should (= count (core-read-result path nil 'replace)))
        (should (equal new (buffer-string)))
        (unless (equal new old)
          (undo-only 1)
          (should (equal old (buffer-string))))))))

(ert-deftest core-file-async-replace-shared-middle ()
  ;; A suffix candidate may become an interior run after a later mismatch.
  (let* ((middle (make-string 800000 ?中))
         (old (concat "a" middle "b"))
         (new (concat "x" middle "y")))
    (core-with-read-file (encode-coding-string new 'utf-8-unix)
      (insert old)
      (should (= (length new) (core-read-result path nil 'replace)))
      (should (equal new (buffer-string)))
      (undo-only 1)
      (should (equal old (buffer-string))))))

(ert-deftest core-file-async-replace-matched-output ()
  ;; The mismatch shifts the suffix by three bytes.  Preserve the
  ;; partial delivery before it, and coalesce matching suffix spans.
  (let* ((head (make-string 180000 ?a))
         (tail (make-string 220000 ?z))
         (new (concat head "𠀀" tail))
         (old (concat head "x" tail))
         (read-process-output-max 8192)
         (receive (symbol-function 'cf-emacs--receive-match))
         (hits 0) (shared 0))
    (core-with-read-file (encode-coding-string new 'utf-8-unix)
      (insert old)
      (cl-letf (((symbol-function 'cf-emacs--receive-match)
                 (lambda (state match)
                   (cl-incf hits)
                   (funcall receive state match)
                   (setq shared (max shared (length (cf-emacs--read-fragments state)))))))
        (should (= 1 (core-read-result path nil 'replace))))
      (should (> hits 2))
      (should (<= shared 3))
      (should (equal new (buffer-string)))
      (undo-only 1)
      (should (equal old (buffer-string))))))

(ert-deftest core-file-async-replace-wrapped-filter ()
  (core-with-read-file (make-string 300000 ?a)
    (insert (make-string 300000 ?a))
    (let ((seen 0) other)
      (should
       (= 0 (core-read-result
             path
             (lambda (process)
               (let ((original (process-filter process)))
                 (set-process-filter
                  process (lambda (p data)
                            (cl-incf seen)
                            (unless (stringp data) (setq other t))
                            (funcall original p data)))))
             'replace)))
      (should (> seen 1))
      (should-not other))))

(ert-deftest core-file-async-replace-output-lifetime ()
  ;; A pending comparison keeps its snapshot alive.  A filter switch
  ;; must drop it before delivering any bytes to a new consumer.
  (dolist (switch '(nil t))
    (core-with-read-file (make-string 131072 ?a)
      (let* ((read-process-output-max 8192)
             deliveries
             (receive (lambda (_ data) (push data deliveries)))
             (proc (make-process :name "cf-match-test" :buffer nil
                                 :command (list "cat" path) :coding 'no-conversion
                                 :connection-type 'pipe :filter receive :noquery t
                                 :sentinel #'ignore)))
        (unwind-protect
            (progn
              (should (internal--process-match-next-output
                       proc (internal--snapshot-fragment (make-string 131072 ?a)) 0 131072))
              (when switch (set-process-filter proc (lambda (p data) (funcall receive p data))))
              (garbage-collect)
              (with-timeout (5 (ert-fail "Pipe timeout"))
                (while (process-live-p proc) (accept-process-output proc 0.05)))
              (setq deliveries (nreverse deliveries))
              (should (> (length deliveries) 1))
              (if switch
                  (should (stringp (car deliveries)))
                (pcase-let ((`[,bytes ,chars ,origin ,prefix ,suffix] (car deliveries)))
                  (should (and (= bytes chars) (zerop origin) prefix suffix))))
              (should (seq-every-p #'stringp (cdr deliveries))))
          (when (process-live-p proc) (delete-process proc)))))))

(ert-deftest core-file-async-replace-failure ()
  (dolist (action '(cancel narrow change hook stale))
    (core-with-read-file "new"
      (insert "old")
      (let ((before-change-functions
             (when (eq action 'hook) (list (lambda (&rest _) (error "Hook failed"))))))
        (should
         (eq 'error
             (car (core-read-result
                   path
                   (lambda (process)
                     (pcase action
                       ('cancel (cf-emacs-cancel-file-read process))
                       ('narrow (narrow-to-region 1 2))
                       ('change (insert " edit"))
                       ('stale
                        (let ((finish (process-sentinel process)))
                          (set-process-sentinel
                           process
                           (lambda (p event)
                             (write-region "other" nil path nil 'silent)
                             (funcall finish p event)))))))
                   'replace)))))
      (widen)
      (should (equal (buffer-string) (if (eq action 'change) "old edit" "old"))))))

(ert-deftest core-file-async-framing ()
  (let ((state (cf-emacs--make-read)))
    (dolist (s '("1" "1 2 3" " 4 5 6 7" "\n中" "😀" "1234"))
      (cf-emacs--receive-read state (encode-coding-string s 'utf-8-unix)))
    (should (= 11 (cf-emacs--read-bytes state)))
    (cf-emacs--freeze-read state)
    (should (= 6 (cf-emacs--read-characters state)))
    (should (equal (internal--snapshot-copy-text
                    (car (cf-emacs--read-fragments state)))
                   "中😀1234"))
    (should-error (cf-emacs--receive-read state "!")))
  (dolist (bad '("\n" "-1\n" "x" "123456789012345678901" "0\nx"))
    (should-error (cf-emacs--receive-read (cf-emacs--make-read) bad))))

(ert-deftest core-file-async-byte-boundaries ()
  ;; Force each possible cut through a four-byte scalar.  The first
  ;; delivery can itself end with a partial scalar at the block limit.
  (dotimes (offset 4)
    (let* ((state (cf-emacs--make-read))
           (block cf-emacs--read-block)
           (text (concat (make-string (- block offset) ?a) "😀中é\0\r\n"))
           (bytes (encode-coding-string text 'utf-8-unix)))
      (cf-emacs--receive-read state (format "%d 2 3 4 5 6 7\n" (length bytes)))
      (cf-emacs--receive-read state (substring bytes 0 block))
      (cl-loop for i from block below (length bytes)
               do (cf-emacs--receive-read state (substring bytes i (1+ i))))
      (should (= 0 (cf-emacs--read-pending state)))
      (should (= (length text) (cf-emacs--read-characters state)))
      (let ((parts (reverse (cf-emacs--read-fragments state))))
        (should (= 2 (length parts)))
        (should (equal text (mapconcat #'internal--snapshot-copy-text parts "")))))))

(ert-deftest core-file-async-tiny-deliveries ()
  (let* ((state (cf-emacs--make-read))
         (text (concat "ab" (make-string 600 ?😀) "中"))
         (bytes (encode-coding-string text 'utf-8-unix)))
    (cf-emacs--receive-read state (format "%d 2 3 4 5 6 7\n" (length bytes)))
    (dotimes (i (length bytes))
      (cf-emacs--receive-read state (substring bytes i (1+ i)))
      (should (< (cf-emacs--read-deliveries state) 1024)))
    (should (= 0 (cf-emacs--read-pending state)))
    (should (= 0 (cf-emacs--read-deliveries state)))
    (should (equal text (mapconcat #'internal--snapshot-copy-text
                                  (reverse (cf-emacs--read-fragments state)) "")))))

(ert-deftest core-file-async-raw-validation ()
  (let* ((bytes (encode-coding-string "😀" 'utf-8-unix))
         (chunks (vector (substring bytes 0 2) "" (substring bytes 2))))
    (should-error (internal--snapshot-utf8-chunks chunks 3))
    (should-error (internal--snapshot-utf8-chunks (vector (aref chunks 0)) 4))
    (should-error (internal--snapshot-utf8-chunks (vector (aref chunks 2)) 4))
    (should-error (internal--snapshot-utf8-chunks ["中"] 4))
    (should-error (internal--snapshot-utf8-chunks [nil] 4))
    (pcase-let ((`[,size ,count ,storage]
                 (internal--snapshot-utf8-chunks chunks 4)))
      (should (= 4 size))
      (should (= 1 count))
      (aset (aref chunks 0) 0 0)
      (garbage-collect)
      (should (equal "😀" (internal--snapshot-copy-text storage)))))
  (let ((state (cf-emacs--make-read)))
    (cf-emacs--receive-read state "2 2 3 4 5 6 7\n")
    (cf-emacs--receive-read state (unibyte-string #xf0))
    (should-error (cf-emacs--receive-read state (unibyte-string #x90)))))

(ert-deftest core-file-async-fragment-lifetime ()
  (should-error (internal--snapshot-fragment [nil]))
  (should-error (internal--snapshot-fragment (unibyte-string #xff)))
  (let* ((input (copy-sequence "a中"))
         (left (internal--snapshot-fragment input))
         (right (internal--snapshot-fragment "😀"))
         (joined (internal--snapshot-fragment (vector left right left))))
    (aset input 0 ?z)
    (setq left nil right nil)
    (garbage-collect)
    (should (zerop (internal--snapshot-copied-bytes joined)))
    (should (equal "a中😀a中" (internal--snapshot-copy-text joined)))))

(ert-deftest core-file-async-shared-insertion ()
  ;; Inspect the exact published root even if GC runs before the callback.
  (let ((text (make-string 1200000 ?中)))
    (core-with-read-file (encode-coding-string text 'utf-8-unix)
      (insert "😀b")
      (goto-char 2)
      (let ((old (cf-emacs-buffer-snapshot)))
        (should (equal (length text) (core-read-result path)))
        (let ((storage (internal--snapshot-root)))
          (should storage)
          (should (<= (internal--snapshot-copied-bytes storage) 5))
          (garbage-collect)
          (should (equal (internal--snapshot-copy-text storage) (concat "😀" text "b"))))
        (should (equal "😀b" (cf-emacs-snapshot-text old)))
        (undo-only 1)
        (should (equal "😀b" (buffer-string)))))))

(ert-deftest core-file-async-empty ()
  (core-with-read-file ""
    (insert "same")
    (let ((tick (buffer-chars-modified-tick)))
      (should (equal 0 (core-read-result path)))
      (should (= tick (buffer-chars-modified-tick))))))

(ert-deftest core-file-async-errors ()
  (dolist (bad (list (unibyte-string #xc0 #x80) (unibyte-string #xed #xa0 #x80)
                     (concat (make-string 65535 ?x) (unibyte-string #xf0 #x90))))
    (core-with-read-file bad
      (insert "same")
      (should (string-match-p "invalid UTF-8" (error-message-string (core-read-result path))))
      (should (equal "same" (buffer-string)))))
  (core-with-read-file "x"
    (should-error (cf-emacs-insert-file-async (concat path ".gz")) :type 'user-error)
    (should (string-match-p "regular file" (error-message-string
                                            (core-read-result temporary-file-directory))))
    (delete-file path)
    (should (string-match-p "Cannot open" (error-message-string (core-read-result path))))
    (should (zerop (buffer-size)))))

(ert-deftest core-file-async-stale ()
  (dolist (action '(edit narrow rename readonly kill))
    (core-with-read-file "incoming"
      (insert "original")
      (let ((answer (core-read-result
                     path (lambda (_)
                            (pcase action
                              ('edit (insert "!"))
                              ('narrow (narrow-to-region 1 4))
                              ('rename (setq buffer-file-name (concat path ".other")))
                              ('readonly (setq buffer-read-only t))
                              ('kill (kill-buffer (current-buffer))))))))
        (should (consp answer))
        (unless (eq action 'kill)
          (widen)
          (should (equal (buffer-string) (if (eq action 'edit) "original!" "original"))))))))

(ert-deftest core-file-async-protection ()
  (core-with-read-file "incoming"
    (let ((buffer-read-only t))
      (should-error (cf-emacs-insert-file-async path) :type 'buffer-read-only))
    (buffer-disable-undo)
    (should-error (cf-emacs-insert-file-async path) :type 'user-error)))

(ert-deftest core-file-async-rollback ()
  (core-with-read-file "incoming"
    (insert "keep")
    (add-hook 'after-change-functions (lambda (&rest _) (error "Reject edit")) nil t)
    (should (string-match-p "Reject edit" (error-message-string (core-read-result path))))
    (should (equal "keep" (buffer-string)))))

(ert-deftest core-file-async-cancel ()
  (core-with-read-file (make-string 4000000 ?x)
    (insert "keep")
    (let ((answer (core-read-result path #'delete-process)))
      (should (string-match-p "cancelled" (error-message-string answer)))
      (should (equal (buffer-string) "keep")))))

(ert-deftest core-file-async-stop-stale-stream ()
  (core-with-read-file (make-string 4000000 ?x)
    (let* ((target (current-buffer))
           state
           (answer
            (core-read-result
             path (lambda (p)
                    (setq state (process-get p 'cf-file-read))
                    (let ((filter (process-filter p)))
                      (set-process-filter
                       p (lambda (proc chunk)
                           ;; Invalidate only after a fragment has been built.
                           (when (cf-emacs--read-fragments state)
                             (with-current-buffer target (insert "!")))
                           (funcall filter proc chunk))))))))
      (should (string-match-p "target changed" (error-message-string answer)))
      (should (equal "!" (buffer-string)))
      (should (<= cf-emacs--read-block (cf-emacs--read-bytes state) 2100000))
      (should-not (cf-emacs--read-fragments state))
      (should-not (cf-emacs--read-chunks state)))))

(ert-deftest core-file-async-abort-protocol-error ()
  (core-with-read-file (make-string 4000000 ?x)
    (let* ((answer
            (core-read-result
             path (lambda (p)
                    (let ((filter (process-filter p)))
                      (set-process-filter p (lambda (proc _)
                                              (funcall filter proc "invalid\n"))))))))
      (should (string-match-p "Invalid file header" (error-message-string answer)))
      (should (zerop (buffer-size))))))

(ert-deftest core-file-async-cancel-selected ()
  (core-with-read-file (make-string 4000000 ?x)
    (let* (inserts visits
           (visit (cf-emacs-find-file-async path (lambda (r) (push r visits))))
           (insert-job (cf-emacs-insert-file-async path (lambda (r) (push r inserts))))
           (state (process-get visit 'cf-file-read))
           (visit-filter (process-filter visit))
           (insert-filter (process-filter insert-job)))
      (unwind-protect
          (progn
            ;; A single Cocoa event-loop turn can drain either pipe.
            ;; Keep both choices live until the cancellation prompt.
            (set-process-filter insert-job t)
            (set-process-filter
             visit (lambda (proc bytes)
                     (funcall visit-filter proc bytes)
                     (when (cf-emacs--read-fragments state)
                       (set-process-filter proc t))))
            (should-error (cf-emacs-cancel-file-read) :type 'user-error)
            (should-error (cf-emacs-cancel-file-read 'other) :type 'user-error)
            (with-timeout (8 (ert-fail "No visit data"))
              (while (not (cf-emacs--read-fragments state))
                (when visits (ert-fail (list "Visit ended before cancellation" visits)))
                (accept-process-output visit 0.05)))
            (with-temp-buffer
              (cl-letf (((symbol-function 'completing-read)
                         (lambda (_prompt choices &rest _)
                           (car (rassq visit choices)))))
                (call-interactively #'cf-emacs-cancel-file-read)))
            (should-error (cf-emacs-cancel-file-read visit) :type 'user-error)
            (should-not (process-get visit 'cf-file-read))
            (should-not (cf-emacs--read-fragments state))
            (should-not (find-buffer-visiting path))
            (should (= 1 (length visits)))
            (should (string-match-p "cancelled" (error-message-string (car visits))))
            (set-process-filter insert-job insert-filter)
            (with-timeout (8 (ert-fail "Insertion timed out"))
              (while (not inserts) (accept-process-output insert-job 0.05)))
            (should (equal inserts '(4000000)))
            (should (= 4000000 (buffer-size)))
            (should-not (process-get insert-job 'cf-file-read)))
        (dolist (p (list visit insert-job))
          (when (process-live-p p) (delete-process p)))))))

(ert-deftest core-file-async-cancel-reentrant ()
  (core-with-read-file (make-string 4000000 ?x)
    (let* (answers
           (proc (cf-emacs-insert-file-async path (lambda (r) (push r answers))))
           (sentinel (process-sentinel proc)))
      (unwind-protect
          (progn
            (call-interactively #'cf-emacs-cancel-file-read)
            (funcall sentinel proc "late notification")
            (should (= 1 (length answers)))
            (should (string-match-p "cancelled" (error-message-string (car answers))))
            (should (zerop (buffer-size))))
        (when (process-live-p proc) (delete-process proc))))))

(ert-deftest core-file-async-transient-restriction ()
  (core-with-read-file "incoming"
    (insert "original")
    (let* ((target (current-buffer))
           (answer
            (core-read-result
             path (lambda (p)
                    (let ((filter (process-filter p)))
                      (set-process-filter
                       p (lambda (proc chunk)
                           (with-current-buffer target
                             (save-restriction
                               (narrow-to-region 1 3)
                               (funcall filter proc chunk))))))))))
      (should (equal answer 8))
      (should (equal (buffer-string) "originalincoming")))))

(ert-deftest core-file-async-replaced ()
  ;; The unread pipe holds the worker before its final identity check.
  (core-with-read-file (make-string 4000000 ?x)
    (let* (replaced
           (answer
            (core-read-result
             path (lambda (proc)
                    (let ((filter (process-filter proc)))
                      (set-process-filter
                       proc (lambda (p chunk)
                              (unless replaced
                                (setq replaced t)
                                (let ((other (make-temp-file "cf-other-" nil nil "other")))
                                  (rename-file other path t)))
                              (funcall filter p chunk))))))))
      (should replaced)
      (should (string-match-p "changed while reading" (error-message-string answer)))
      (should (zerop (buffer-size))))))

(ert-deftest core-file-async-event-loop ()
  (core-with-read-file (make-string 4000000 ?x)
    (let* (fired
           (answer (core-read-result
                    path (lambda (p)
                           (run-at-time 0 nil
                                        (lambda () (setq fired (process-live-p p))))))))
      (should fired)
      (should (equal 4000000 answer))
      (should (= 4000000 (buffer-size))))))

(ert-deftest core-file-async-visit ()
  (should (cf-emacs-capability-p 'async-file-visit))
  (pcase-dolist (`(,coding ,text)
                 '((utf-8-unix "")
                   (utf-8-with-signature-unix "")
                   (utf-16le-with-signature-unix "")
                   (utf-16be-with-signature-unix "\ufeff中😀\0a\r\nb\nc\r")
                   (utf-16le-with-signature-dos "漢字\n😀\n")
                   (utf-16be-with-signature-mac "一\n二\n")
                   (utf-8-with-signature-dos "中😀\0\nline\n")
                   (utf-8-with-signature-mac "a\nb\n")
                   (utf-8-mac "a\n")
                   (utf-8-dos "a\n\n")
                   (utf-8-with-signature-unix "\ufeffa\r\nb\nc\r")
                   (utf-8-unix "a\rb\r\n")))
    (core-with-read-file (encode-coding-string text coding)
      (let* ((calls 0)
             (find-file-hook (list (lambda () (cl-incf calls))))
             (buffer (core-read-result path nil t)))
        (should (bufferp buffer))
        (unwind-protect
            (with-current-buffer buffer
              (should (= calls 1))
              (should (eq major-mode 'text-mode))
              (should (eq buffer-file-coding-system coding))
              (should (equal (buffer-string) text))
              (should (equal (point) 1))
              (should-not buffer-undo-list)
              (should-not (buffer-modified-p))
              (should (equal buffer-file-name path))
              (should (equal default-directory (file-name-directory path)))
              (should (equal buffer-file-number
                             (file-attribute-file-identifier (file-attributes path))))
              (should (verify-visited-file-modtime buffer))
              (let ((root (internal--snapshot-root buffer)))
                (should (zerop (internal--snapshot-copied-bytes root)))
                (garbage-collect)
                (should (equal (internal--snapshot-copy-text root) text)))
              (goto-char (point-max))
              (insert "end\n")
              (should (buffer-modified-p))
              (let ((make-backup-files nil))
                (save-buffer))
              (should (equal (with-temp-buffer
                               (set-buffer-multibyte nil)
                               (insert-file-contents-literally path)
                               (buffer-string))
                             (encode-coding-string (concat text "end\n") coding))))
          (when (buffer-live-p buffer)
            (with-current-buffer buffer (set-buffer-modified-p nil))
            (kill-buffer buffer)))))))

(ert-deftest core-file-async-visit-boundary ()
  ;; The first CR is byte 65535, the last byte of a worker block.
  (let ((prefix (make-string 65532 ?x)))
    (dolist (ending '("\r\n" "\n" "\r"))
      (let* ((raw (concat "\ufeff" prefix "\r\n中" ending))
             (dos (equal ending "\r\n")))
        (core-with-read-file (encode-coding-string raw 'utf-8-unix)
          (let ((buffer (core-read-result path nil t)))
            (should (bufferp buffer))
            (unwind-protect
                (with-current-buffer buffer
                  (should (eq buffer-file-coding-system
                              (if dos 'utf-8-with-signature-dos
                                'utf-8-with-signature-unix)))
                  (should (equal (buffer-string)
                                 (if dos (concat prefix "\n中\n") (substring raw 1)))))
              (kill-buffer buffer))))))))

(ert-deftest core-file-async-visit-cached-prefix ()
  ;; The first block ends inside a scalar after the BOM.  Detect the
  ;; ending in a later block without moving the stream past that scalar.
  (let ((prefix (concat (make-string 65531 ?x) "😀" (make-string 65536 ?y))))
    (pcase-dolist (`(,suffix ,coding ,decoded)
                   '(("" utf-8-with-signature-unix "")
                     ("\r" utf-8-with-signature-mac "\n")
                     ("\r\n" utf-8-with-signature-dos "\n")
                     ("\r\n\r" utf-8-with-signature-unix "\r\n\r")))
      (core-with-read-file (encode-coding-string (concat prefix suffix)
                                               'utf-8-with-signature-unix)
        (let ((buffer (core-read-result path nil t)))
          (should (bufferp buffer))
          (unwind-protect
              (with-current-buffer buffer
                (should (eq buffer-file-coding-system coding))
                (should (equal (buffer-string) (concat prefix decoded))))
            (kill-buffer buffer)))))))

(ert-deftest core-file-async-visit-mixed-prefix ()
  ;; A lone CR and a pair make further probing unnecessary.  The worker
  ;; must still stream and validate all subsequent bytes.
  (let ((text (concat "a\rb\r\n" (make-string 131072 ?x) "\r\n")))
    (core-with-read-file text
      (let ((buffer (core-read-result path nil t)))
        (should (bufferp buffer))
        (unwind-protect
            (with-current-buffer buffer
              (should (eq buffer-file-coding-system 'utf-8-unix))
              (should (equal (buffer-string) text)))
          (kill-buffer buffer))))
    (core-with-read-file (concat text (unibyte-string #xff))
      (let ((result (core-read-result path nil t)))
        (should (string-match-p "invalid UTF-8" (error-message-string result)))
        (should-not (find-buffer-visiting path))))))

(ert-deftest core-file-async-visit-race ()
  (core-with-read-file "from disk"
    (let (existing callback)
      (unwind-protect
          (progn
            (should
             (eq (core-read-result
                  path (lambda (_)
                         (setq existing (find-file-noselect path))
                         (with-current-buffer existing (insert "dirty "))) t)
                 existing))
            (should (eq existing (cf-emacs-find-file-async path (lambda (r) (setq callback r)))))
            (should (eq callback existing))
            (with-current-buffer existing
              (should (buffer-modified-p))
              (should (equal (buffer-string) "dirty from disk"))))
        (when (buffer-live-p existing)
          (with-current-buffer existing (set-buffer-modified-p nil))
          (kill-buffer existing))))))

(ert-deftest core-file-async-visit-replaced-after-exit ()
  (core-with-read-file "first"
    (let* ((timestamp (file-attribute-modification-time (file-attributes path)))
           (result
            (core-read-result
             path (lambda (process)
                    (let ((sentinel (process-sentinel process)))
                      (set-process-sentinel
                       process
                       (lambda (p event)
                         (let ((other (make-temp-file "cf-new-" nil nil "other")))
                           (set-file-times other timestamp)
                           (rename-file other path t))
                         (funcall sentinel p event))))) t)))
      (should (string-match-p "changed before visit" (error-message-string result)))
      (should-not (find-buffer-visiting path)))))

(ert-deftest core-file-async-visit-failure ()
  (core-with-read-file (unibyte-string #xff)
    (should (consp (core-read-result path nil t)))
    (should-not (find-buffer-visiting path)))
  (core-with-read-file (make-string 4000000 ?x)
    (should (consp (core-read-result path #'delete-process t)))
    (should-not (find-buffer-visiting path))))

(ert-deftest core-file-async-visit-link ()
  (core-with-read-file "protected"
    (let ((link (concat path ".link")) buffer)
      (unwind-protect
          (progn
            (make-symbolic-link path link)
            (set-file-modes path #o444)
            (setq buffer (core-read-result link nil t))
            (should (bufferp buffer))
            (with-current-buffer buffer
              (should buffer-read-only)
              (should (equal buffer-file-truename (abbreviate-file-name (file-truename path))))
              (should (eq buffer (cf-emacs-find-file-async path #'ignore)))))
        (when (buffer-live-p buffer) (kill-buffer buffer))
        (delete-file link)))))

(ert-deftest core-file-async-visit-hook-error ()
  (core-with-read-file "disk"
    (let ((find-file-hook (list (lambda () (insert "edit ") (error "Hook failed"))))
          buffer)
      (unwind-protect
          (let ((result (core-read-result path nil t)))
            (setq buffer (find-buffer-visiting path))
            (should (string-match-p "Hook failed" (error-message-string result)))
            (with-current-buffer buffer
              (should (buffer-modified-p))
              (should (equal (buffer-string) "edit disk"))))
        (when (buffer-live-p buffer)
          (with-current-buffer buffer (set-buffer-modified-p nil))
          (kill-buffer buffer))))))

(ert-deftest core-file-async-panel-visit ()
  (skip-unless (cf-emacs-capability-p 'async-file-panel))
  ;; Supply only the panel result.  Exercise the real timer and UTF-8 worker.
  (dolist (moved '(nil t))
    (core-with-read-file "chosen\r\n"
      (save-window-excursion
        (let ((origin (current-buffer))
              (other (generate-new-buffer " *changed*"))
              (polls 0) buffer)
          (unwind-protect
              (cl-letf (((symbol-function 'ns--open-file-sheet)
                         (lambda (action)
                           (cond ((stringp action) t)
                                 ((eq action t) (ert-fail "Unexpected dismissal"))
                                 ((= (cl-incf polls) 2) path)))))
                (switch-to-buffer origin)
                (cf-emacs-open-file-panel)
                (when moved (switch-to-buffer other))
                (with-timeout (5 (ert-fail "Panel visit timed out"))
                  (while (not (setq buffer (find-buffer-visiting path)))
                    (accept-process-output nil 0.02)))
                (should (= polls 2))
                (should-not cf-emacs--panel-timer)
                (should (equal (with-current-buffer buffer (buffer-string))
                               "chosen\n"))
                (should (eq (window-buffer) (if moved other buffer))))
            (when (buffer-live-p buffer) (kill-buffer buffer))
            (kill-buffer other)))))))

(ert-deftest core-file-async-visit-window ()
  (skip-unless (display-graphic-p))
  (dolist (moved '(nil t))
    (core-with-read-file "visible"
      (save-window-excursion
        (let ((other (generate-new-buffer " *another*")) buffer)
          (unwind-protect
              (progn
                (switch-to-buffer (current-buffer))
                (let ((p (funcall-interactively #'cf-emacs-find-file-async path)))
                  (when moved (switch-to-buffer other))
                  (with-timeout (8 (ert-fail "Visit timed out"))
                    (while (process-live-p p) (accept-process-output p 0.05))
                    (accept-process-output p 0.01)))
                (setq buffer (find-buffer-visiting path))
                (should (buffer-live-p buffer))
                (should (eq (window-buffer) (if moved other buffer))))
            (when (buffer-live-p buffer) (kill-buffer buffer))
            (kill-buffer other)))))))

(ert-deftest core-file-async-load-guards ()
  (with-temp-buffer
    (let ((fragment (internal--snapshot-fragment "中😀")))
      (buffer-enable-undo)
      (should-error (internal--snapshot-load fragment))
      (buffer-disable-undo)
      (let ((buffer-read-only t))
        (should-error (internal--snapshot-load fragment)))
      (should-error (internal--snapshot-load (internal--buffer-snapshot)))
      (insert "keep")
      (should-error (internal--snapshot-load fragment))
      (should (equal "keep" (buffer-string))))))

;;; file-async-tests.el ends here
