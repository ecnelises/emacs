;;; encoding-range-tests.el --- Unicode selection differential test -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'cl-lib)
(require 'core-gap-fixture
         (expand-file-name "gap-fixture" (file-name-directory load-file-name)))
(require 'ert)
(require 'ert-x)

(defun core-mixed-undo--fragment ()
  (car (cl-find-if (lambda (entry) (undo-text-p (car-safe entry)))
                   buffer-undo-list)))

(ert-deftest core-mixed-undo-replay ()
  (dolist (prefix (list "前" (byte-to-string 254)))
    (with-temp-buffer
      (let* ((undo-outer-limit nil)
             (text (concat "a" (make-string 8999 ?𠀀) (byte-to-string 255)
                           (make-string 12000 ?漢))))
        (put-text-property 8999 9002 'face 'bold text)
        (insert prefix text "後")
        (buffer-enable-undo)
        (let* ((marker (copy-marker 9002 t))
               (end (1- (point-max)))
               (extracted (delete-and-extract-region 2 end))
               (part (core-mixed-undo--fragment)))
          (should (eq (type-of part) 'undo-fragment))
          (should-error (internal--snapshot-copy-text part))
          (should (= (undo-text-length part) (length text)))
          (should (equal-including-properties extracted text))
          (aset extracted 0 ?b)
          (set-text-properties 0 (length extracted) nil extracted)
          (should (equal-including-properties (undo-text-string part) text))
          (should (eq (null (internal--buffer-snapshot)) (not (equal prefix "前"))))
          (undo-boundary)
          (garbage-collect)
          (undo-only 1)
          (should (= marker 9002))
          (should (equal-including-properties (buffer-substring 2 end) text))
          (should-not (internal--buffer-snapshot))
          (undo-redo 1)
          (should (equal (buffer-string) (concat prefix "後")))
          (undo-boundary)
          (garbage-collect)
          (undo-only 1)
          (should (equal-including-properties (buffer-substring 2 end) text)))))))

(ert-deftest core-mixed-undo-restricted-replacement ()
  (dolist (middle (list "字" (byte-to-string 255)))
    (with-temp-buffer
      (let ((text (concat (make-string 11000 ?漢) middle "終")))
        (insert (byte-to-string 254) text "後")
        (narrow-to-region 2 (1- (point-max)))
        (buffer-enable-undo)
        (replace-region-contents (point-min) (point-max) "x" 0)
        (let ((part (core-mixed-undo--fragment)))
          (should (eq (type-of part) 'undo-fragment))
          (should (equal (undo-text-string part) text)))
        (primitive-undo 1 buffer-undo-list)
        (should (equal (buffer-string) text))
        (widen)
        (should (equal (buffer-string) (concat (byte-to-string 254) text "後")))
        (should-not (internal--buffer-snapshot))))))

(ert-deftest core-mixed-undo-detached ()
  (let ((text (concat (make-string 20000 ?漢) (byte-to-string 255))) part)
    (with-temp-buffer
      (insert text)
      (buffer-enable-undo)
      (let ((buffer-access-fontify-functions
             (list (lambda (&rest _) (garbage-collect)))))
        (delete-region (point-min) (point-max)))
      (setq part (core-mixed-undo--fragment))
      (should (eq (type-of part) 'undo-fragment))
      (let* ((target (current-buffer))
             (undo-outer-limit 50000)
             size
             (undo-outer-limit-function
              (lambda (n)
                (when (eq target (current-buffer)) (setq size n))
                t)))
        (garbage-collect)
        (should (>= size (string-bytes text)))))
    (garbage-collect)
    (with-temp-buffer
      (insert (byte-to-string 253))
      (internal--undo-insert part)
      (should (equal (buffer-string) (concat (byte-to-string 253) text)))
      (should-not (internal--buffer-snapshot)))))

(ert-deftest core-encoding-random-ranges ()
  ;; Keep the seed local and independent of the editor's random state.
  (let* ((seed 51271)
         (alphabet [0 13 10 ?a ?é ?中 ?😀 ?𠀀 #x10ffff #x0301 #xfeff])
         (chars (make-vector 40000 0))
         (codecs [utf-8 utf-8-auto utf-8-with-signature-dos utf-8-mac
                  utf-16 utf-16le-dos utf-16le-with-signature-mac
                  utf-16be-with-signature-dos raw-text-dos raw-text-mac]))
    (cl-labels ((pick (n)
                  (setq seed (logand #x7fffffff (+ (* 1103515245 seed) 12345)))
                  (mod seed n)))
      (dotimes (i (length chars))
        (aset chars i (aref alphabet (pick (length alphabet)))))
      (let ((text (concat chars)))
        (with-temp-buffer
          (dotimes (i 80)
            (insert (substring text (* i 500) (* (1+ i) 500))))
          (internal--buffer-snapshot)
          (dotimes (i 4000)
            ;; Exercise short final spans as well as multi-leaf ranges.
            (let* ((a (pick (1+ (length text))))
                   (limit (min (- (length text) a) (if (< i 2000) 8 22000)))
                   (b (+ a (pick (1+ limit))))
                   (codec (aref codecs (mod i (length codecs))))
                   (expected (encode-coding-string (substring text a b) codec))
                   (actual (encode-coding-region (1+ a) (1+ b) codec t))
                   (source (current-buffer))
                   (multi (with-temp-buffer
                            (let ((target (current-buffer)))
                              (with-current-buffer source
                                (encode-coding-region (1+ a) (1+ b) codec target)))
                            (buffer-string)))
                   (binary (with-temp-buffer
                             (set-buffer-multibyte nil)
                             (let ((target (current-buffer)))
                               (with-current-buffer source
                                 (encode-coding-region (1+ a) (1+ b) codec target)))
                             (buffer-string))))
              (unless (and (not (multibyte-string-p actual)) (equal actual expected)
                           (equal binary expected)
                           (equal multi (string-to-multibyte expected)))
                (ert-fail (list i codec a b)))))
          (should (internal--buffer-view-deferred-p)))))))

(ert-deftest core-encoding-pinned-target ()
  (dolist (binary '(t nil))
    (dolist (coding '(utf-8-unix utf-8-with-signature-dos utf-16le-with-signature-dos
                      utf-16be-mac utf-16 raw-text-dos))
      (dolist (body (list "x" "\n" "漢𠀀\0\n" (concat (make-string 18000 ?😀) "\r\nx")))
        (with-temp-buffer
          (when binary (set-buffer-multibyte nil))
          (insert "[]")
          (goto-char 2)
          (buffer-enable-undo)
          (let* ((target (current-buffer))
                 (raw (encode-coding-string body coding))
                 (expected (if binary raw (string-to-multibyte raw)))
                 (right (copy-marker 2 t)))
            (with-temp-buffer
              (insert "前" body "後")
              (let ((source (current-buffer)))
                (with-current-buffer target
                  (setq-local before-change-functions
                              (list (lambda (&rest _)
                                      (kill-buffer source)
                                      (garbage-collect)))))
                (should (= (length expected)
                           (encode-coding-region 2 (1- (point-max)) coding target)))))
            (should (= (point) 2))
            (should (= right (+ 2 (length expected))))
            (should (equal (buffer-substring 2 right) expected))
            (setq-local before-change-functions nil)
            (primitive-undo 1 buffer-undo-list)
            (should (equal (buffer-string) "[]"))
            (unless binary
              (should (internal--buffer-view-deferred-p)))))))))

(ert-deftest core-encoding-escaped-splice ()
  (require 'cf-emacs-refactoring)
  (let ((body (apply #'concat (make-list 6500 "中𠀀\0\n")))
        (edge (make-string 20000 ?𠀀)))
    (dolist (coding '(utf-8-dos utf-16le-with-signature-dos raw-text-mac))
      (let ((expected (string-to-multibyte (encode-coding-string body coding))))
        (dolist (kind '(same separate mixed))
          (with-temp-buffer
            (insert edge)
            (when (eq kind 'mixed) (insert (byte-to-string 255)))
            (let ((at (point)) (target (current-buffer)))
              (when (eq kind 'same) (insert body))
              (insert edge)
              (goto-char at)
              (jank-profiler-reset)
              (if (eq kind 'same)
                  (encode-coding-region at (+ at (length body)) coding)
                (with-temp-buffer
                  (insert body)
                  (encode-coding-region 1 (point-max) coding target)))
              (should (equal expected (buffer-substring at (+ at (length expected)))))
              (should-not (assq 'rope-materialize (jank-profiler-summary)))
              (delete-region at (+ at (length expected)))
              (when (eq kind 'mixed)
                (should (= (char-before at) (unibyte-char-to-multibyte 255)))
                (delete-region (1- at) at))
              (should (internal--buffer-view-deferred-p))
              (should (equal (buffer-string) (concat edge edge))))))))))

(ert-deftest core-mixed-output-streams ()
  (require 'cf-emacs-refactoring)
  (ert-with-temp-file path
    (let* ((raw (string-to-multibyte (apply #'unibyte-string (number-sequence 128 255))))
           (body (concat (make-string 32766 ?a) raw "𠀀\n\0\r"
                         (make-string 50000 ?中) raw (make-string 70000 ?\n)))
           (cut 32773))
      (with-temp-buffer
        (insert "前" body "後")
        (narrow-to-region 2 (1- (point-max)))
        (dolist (coding '(utf-8-unix utf-8-with-signature-dos utf-16be-with-signature-mac
                          utf-16le-dos raw-text-dos no-conversion japanese-shift-jis))
          (let* ((coding-system-for-write coding)
                 (write-region-annotate-functions
                  (list (lambda (beg end)
                          (list (cons (+ beg cut) "注\n") (cons end "尾")))))
                 (expected (encode-coding-string
                            (concat (substring body 0 cut) "注\n" (substring body cut) "尾")
                            coding))
                 (plain (encode-coding-string body coding)))
            (jank-profiler-reset)
            (write-region (point-min) (point-max) path nil 'silent)
            (should (equal plain (encode-coding-region (point-min) (point-max) coding t)))
            (should-not (assq 'rope-materialize (jank-profiler-summary)))
            (with-temp-buffer
              (set-buffer-multibyte nil)
              (insert-file-contents-literally path)
              (should (equal expected (buffer-string))))))))))

(ert-deftest core-mixed-copy-ranges ()
  (require 'cf-emacs-refactoring)
  (let* ((raw (apply #'concat (make-list 9000 (unibyte-string 255 128 10 0))))
         (expected (string-to-multibyte raw)))
    (dolist (kind '(mixed flat binary))
      (dolist (replace '(nil t))
        (with-temp-buffer
          (pcase kind
            ('binary (set-buffer-multibyte nil))
            ('flat (core-test-use-gap)))
          (insert "[" (propertize raw 'face 'bold) "]")
          (goto-char 16385)
          (insert "x")
          (delete-char -1)
          (let ((source (current-buffer))
                (end (+ 2 (length raw))))
            (with-temp-buffer
              (insert "前" (byte-to-string 254) (if replace "old" "") "後")
              (goto-char 3)
              (buffer-enable-undo)
              (let ((right (copy-marker (1- (point-max)) t)))
                (jank-profiler-reset)
                (if replace
                    (replace-region-contents 3 6 (vector source 2 end) 0)
                  (insert-buffer-substring source 2 end))
                (should (= right (+ 3 (length raw))))
                (should (equal expected (buffer-substring 3 right)))
                (should (eq 'bold (get-text-property 16385 'face)))
                (should (zerop (compare-buffer-substrings source 2 end nil 3 right)))
                (should-not (assq 'rope-materialize (jank-profiler-summary)))
                (should-not (internal--buffer-snapshot))
                (primitive-undo 1 buffer-undo-list)
                (should (= (char-after 2) (unibyte-char-to-multibyte 254)))
                (delete-region 2 3)
                (should (internal--buffer-view-deferred-p))
                (should (equal (buffer-string) (if replace "前old後" "前後")))))))))))

(ert-deftest core-mixed-overlapping-insertion ()
  (require 'cf-emacs-refactoring)
  (dolist (indirect '(nil t))
    (dolist (pos '(1 3 5 8))
      (with-temp-buffer
        (insert "ab" (byte-to-string 255) "cdef")
        (dotimes (i 7)
          (put-text-property (1+ i) (+ 2 i) 'index i))
        (let ((source (if indirect (clone-indirect-buffer nil nil) (current-buffer)))
              (part (buffer-substring 2 7)))
          (unwind-protect
              (progn
                (goto-char pos)
                (jank-profiler-reset)
                (insert-buffer-substring source 2 7)
                (should (equal-including-properties
                         part (buffer-substring pos (+ pos 5))))
                (should-not (assq 'rope-materialize (jank-profiler-summary))))
            (when indirect (kill-buffer source))))))))

(ert-deftest core-mixed-staged-output ()
  (require 'cf-emacs-refactoring)
  (with-temp-buffer
    (insert "前後")
    (goto-char 2)
    (let ((target (current-buffer)))
      (with-temp-buffer
        (insert "日本語")
        (jank-profiler-reset)
        (encode-coding-region 1 (point-max) 'japanese-shift-jis target))
      (should-not (assq 'rope-materialize (jank-profiler-summary)))
      (decode-coding-region 2 (1- (point-max)) 'japanese-shift-jis)
      (should (internal--buffer-view-deferred-p))
      (should (equal (buffer-string) "前日本語後")))))

(ert-deftest core-decoding-byte-boundaries ()
  ;; Vary the distance to the first leaf boundary.  Include malformed
  ;; sequences followed by complete code points and incomplete tails.
  (let ((seed 193))
    (dotimes (i 500)
      (let* ((bytes (apply #'unibyte-string
                           (cl-loop repeat (+ 2 (% i 23))
                                    collect (progn
                                              (setq seed (logand #x7fffffff
                                                                 (+ (* seed 1103515245) 12345)))
                                              (logand (ash seed -16) 255)))))
             (prefix (make-string (- 32768 (% i 12)) ?x)))
        (with-temp-buffer
          (insert (concat prefix (string-to-multibyte bytes)
                          (string-to-multibyte (byte-to-string 255))))
          (let ((beg (1+ (length prefix))) (end (1- (point-max))))
            (should (equal (detect-coding-string bytes)
                           (detect-coding-region beg end)))
            (dolist (coding '(utf-8-unix utf-16le-unix japanese-shift-jis latin-1
                              utf-8-with-signature-dos raw-text-dos emacs-mule))
              (should (equal (decode-coding-string bytes coding)
                             (decode-coding-region beg end coding t))))))))))

(ert-deftest core-decoding-mixed-storage ()
  (require 'cf-emacs-refactoring)
  (dolist (coding '(utf-8-dos utf-16le-with-signature-dos utf-16 japanese-shift-jis))
    (let* ((body (apply #'concat (make-list 5000 "日本語\n")))
           (bytes (encode-coding-string body coding))
           (expected (decode-coding-string bytes coding))
           (detected (detect-coding-string bytes t)))
      (with-temp-buffer
        (insert "前" (byte-to-string 255) bytes "後")
        (buffer-enable-undo)
        (let ((end (1- (point-max))) (right (copy-marker (1- (point-max)) t)))
          (narrow-to-region 3 end)
          (jank-profiler-reset)
          (should (eq detected (detect-coding-region 3 end t)))
          (should (equal expected (decode-coding-region 3 end coding t)))
          (should (= (length expected) (decode-coding-region 3 end coding)))
          (should (= right (point-max) (+ 3 (length expected))))
          (should (equal expected (buffer-string)))
          (should-not (assq 'rope-materialize (jank-profiler-summary)))
          (widen)
          (should (= (char-after 2) (unibyte-char-to-multibyte 255)))
          (primitive-undo 1 buffer-undo-list)
          (should (equal (buffer-substring 3 end) (string-to-multibyte bytes)))
          (delete-region 2 end)
          (should (internal--buffer-view-deferred-p))
          (should (equal (buffer-string) "前後")))))))

(ert-deftest core-decoding-mixed-target-hook ()
  (require 'cf-emacs-refactoring)
  (dolist (coding '(utf-8-unix japanese-shift-jis))
    (let* ((text (make-string 20000 ?漢))
           (bytes (encode-coding-string text coding)))
      (with-temp-buffer
        (insert "[]" (byte-to-string 255))
        (goto-char 2)
        (let ((target (current-buffer)))
          (with-temp-buffer
            (insert bytes)
            (let ((source (current-buffer)))
              (with-current-buffer target
                (setq-local before-change-functions
                            (list (lambda (&rest _)
                                    (with-current-buffer source
                                      (erase-buffer)
                                      (insert "changed"))
                                    (garbage-collect)))))
              (jank-profiler-reset)
              (should (= (length text)
                         (decode-coding-region 1 (point-max) coding target)))))
          (setq-local before-change-functions nil)
          (should (= 2 (point)))
          (should (equal text (buffer-substring 2 (+ 2 (length text)))))
          (should-not (assq 'rope-materialize (jank-profiler-summary)))
          (delete-region (1- (point-max)) (point-max))
          (should (internal--buffer-view-deferred-p))
          (should (equal (concat "[" text "]") (buffer-string))))))))

(ert-deftest core-encoding-target-recovery ()
  ;; Both a direct encoding and a staged conversion can restore the
  ;; original target's Unicode prefix and suffix on the very next edit.
  (dolist (coding '(utf-8-unix japanese-shift-jis))
    (with-temp-buffer
      (insert "前後")
      (goto-char 2)
      (let ((target (current-buffer)))
        (with-temp-buffer
          (insert "漢字")
          (should (= (length (encode-coding-string "漢字" coding))
                     (encode-coding-region 1 3 coding target)))))
      (should-not (internal--buffer-view-deferred-p))
      (should (= 2 (decode-coding-region 2 (1- (point-max)) coding)))
      (should (internal--buffer-view-deferred-p))
      (should (equal (buffer-string) "前漢字後")))))

(ert-deftest core-encoding-ascii-replacement ()
  (dolist (coding '(utf-8-unix utf-8-dos utf-8-mac raw-text-unix raw-text-mac
                    raw-text-dos utf-8-with-signature-dos))
    (dolist (body (list "x\0\r\ny" (concat (make-string 32765 ?a) "\n\n"
                                           (make-string 65536 ?\n) "b")))
      (let (reference)
        (dolist (flat '(t nil))
          (with-temp-buffer
            (when flat (core-test-use-gap))
            (insert "前" (propertize body 'test-source t) "後")
            (narrow-to-region 2 (1- (point-max)))
            (goto-char (point-max))
            (buffer-enable-undo)
            (let* ((end (copy-marker (point-max) t))
                   (n (encode-coding-region 2 end coding))
                   (state (list n last-coding-system-used (point)
                                (point-max) (marker-position end) (buffer-string))))
              (if flat
                  (setq reference state)
                (should (equal-including-properties state reference))
                (unless (eq coding 'utf-8-with-signature-dos)
                  (should (internal--buffer-view-deferred-p)))
                (primitive-undo 1 buffer-undo-list)
                (should (equal (buffer-string) body))
                (should (get-text-property 2 'test-source))))))))))

(ert-deftest core-encoding-multibyte-replacement ()
  (dolist (coding '(utf-8-with-signature-dos utf-16be-dos utf-16le-mac
                    utf-16be-with-signature-unix raw-text-dos))
    (dolist (body (list "中\0中\n" "🦊\r\né" (concat (make-string 33001 ?中) "\nx")
                        (concat (make-string 4095 ?a) "𠀀\n" (make-string 4096 ?é))))
      (with-temp-buffer
        (insert "前" (propertize body 'source t) "後")
        (buffer-enable-undo)
        (let* ((saved (internal--buffer-snapshot))
               (expected (string-to-multibyte (encode-coding-string body coding)))
               (end (copy-marker (1- (point-max)) t)))
          (should (= (encode-coding-region 2 end coding) (length expected)))
          (should (= (point) (point-max) (1+ end)))
          (should (= (position-bytes end) (+ 4 (string-bytes expected))))
          (should (equal-including-properties (buffer-substring 2 end) expected))
          (when (= (length expected) (string-bytes expected))
            (should (internal--buffer-view-deferred-p)))
          (should (equal (internal--snapshot-copy-text saved) (concat "前" body "後")))
          (primitive-undo 1 buffer-undo-list)
          (should (equal (buffer-string) (concat "前" body "後")))
          (should (get-text-property 2 'source)))))))

(ert-deftest core-encoding-translation-after-change-preparation ()
  (let ((standard-translation-table-for-encode nil))
    (with-temp-buffer
      (insert "x\n")
      (setq-local before-change-functions
                  (list (lambda (&rest _)
                          (setq standard-translation-table-for-encode
                                (make-translation-table '((?x . ?y)))))))
      (encode-coding-region 1 3 'utf-8-dos)
      (should (equal (buffer-string) "y\r\n")))))

;;; encoding-range-tests.el ends here
