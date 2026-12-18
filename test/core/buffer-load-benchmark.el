;;; buffer-load-benchmark.el --- Decode and first snapshot -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'cf-emacs-snapshot)
(require 'core-gap-fixture
         (expand-file-name "gap-fixture" (file-name-directory load-file-name)))

(defun core-benchmark-binary-compact (mib)
  "Measure GC and regrowth after removing three quarters of MIB MiB."
  (let* ((gc-cons-threshold most-positive-fixnum)
         (n (ash mib 20))
         (edge (/ n 8))
         (block (make-string (ash 1 20) 120))
         before after collections growth)
    (dotimes (_ 5)
      (garbage-collect)
      (with-temp-buffer
        (core-test-use-binary-gap)
        (dotimes (_ mib) (insert block))
        (goto-char (1+ (- n edge)))
        (insert (unibyte-string 0 255))
        (delete-region (1+ edge) (- (point) 2))
        (setq before (cdr (internal--buffer-raw-layout)))
        (let ((start (current-time)))
          (garbage-collect)
          (push (* 1000 (float-time (time-since start))) collections))
        (setq after (cdr (internal--buffer-raw-layout)))
        (goto-char (1+ edge))
        (let ((start (current-time)))
          (insert block)
          (push (* 1000 (float-time (time-since start))) growth))
        (unless (and (= (buffer-size) (+ 2 (* 2 edge) (length block)))
                     (= (char-after) 0) (= (char-after (1+ (point))) 255)
                     (= (char-before (point-max)) 120))
          (error "Incorrect binary regrowth"))))
    (princ (format "%d MiB spare %d -> %d GC %.3f ms regrow %.3f ms\n"
                   mib before after (nth 2 (sort collections #'<))
                   (nth 2 (sort growth #'<))))))

(defun core-benchmark--compact (snapshot size row)
  "Keep SNAPSHOT live across deletion and undo in a SIZE character buffer."
  (let* ((undo-outer-limit nil)
         (gc-cons-threshold most-positive-fixnum)
         (at (/ size 8))
         (end (- size at)))
    (buffer-enable-undo)
    (setq buffer-undo-list nil)
    (delete-region (1+ at) (1+ end))
    (let* ((before (cdr (internal--buffer-raw-layout)))
           (start (current-time))
           (_gc (garbage-collect))
           (elapsed (float-time (time-since start)))
           (after (cdr (internal--buffer-raw-layout)))
           (rss (alist-get 'rss (process-attributes (emacs-pid))))
           (tick (current-time)))
      (primitive-undo 1 buffer-undo-list)
      (let ((undo (float-time (time-since tick))))
        (unless (and (= (buffer-size) size)
                     (equal row (cf-emacs-snapshot-text snapshot at (+ at (length row))))
                     (equal row (buffer-substring-no-properties
                                 (1+ at) (+ 1 at (length row)))))
          (error "Incorrect version after compaction and undo"))
        (princ (format "compact gap %d -> %d bytes, GC %.3f ms, RSS %s KiB, undo %.3f ms\n"
                       before after (* 1000 elapsed) (or rss "unknown") (* 1000 undo)))))))

(defun core-benchmark-buffer-load (&optional mib detect append-test)
  "Time a UTF-8 visit of MIB MiB (default 16) and its first snapshot.
With DETECT, let Emacs choose the coding system.
With APPEND-TEST, also time the first insertion at the end of the file.
Use the symbol `middle' instead to time navigation and a midpoint edit.
Use `growth' to paste 96 KiB at the midpoint with the gap at EOF.
Use `file' to insert the first 96 KiB from disk at the same midpoint.
Use `replace' to reload a file with one changed character in the middle.
Use `base64' to reject a non-ASCII prefix with the gap at EOF.
Use `statistics' to time warmed whole-buffer line queries per visit.
Use `compact' to delete the middle three quarters and measure GC and undo."
  (setq mib (or mib 16))
  (let ((path (make-temp-file "buffer-load-"))
        (row (concat "😀中" (make-string 56 ?x) "\n"))
        (coding-system-for-read (unless detect 'utf-8-unix))
        (coding-system-for-write 'utf-8-unix)
        (gc-cons-threshold most-positive-fixnum))
    (unwind-protect
        (progn
          (with-temp-buffer
            (insert row)
            (dotimes (_ 14) (insert-buffer-substring (current-buffer)))
            (dotimes (_ mib)
              (write-region (point-min) (point-max) path t 'silent)))
          (dotimes (_ 3)
            (garbage-collect)
            (let ((buf (generate-new-buffer "buffer-load")))
              (unwind-protect
                  (with-current-buffer buf
                    (let* ((start (current-time))
                           (_visit (insert-file-contents path t))
                           (loaded (current-time))
                           (snapshot (cf-emacs-buffer-snapshot))
                           (end (current-time))
                           (size (* mib (ash 1 14) (length row))))
                      (unless (and (= (buffer-size) size)
                                   (= (1- (position-bytes (point-max))) (* mib 1024 1024))
                                   (equal row (cf-emacs-snapshot-text
                                               snapshot (- size (length row)) size)))
                        (error "Incorrect decoded snapshot"))
                      (princ (format "load %.3f ms, snapshot %.3f ms, total %.3f ms\n"
                                     (* 1000 (float-time (time-subtract loaded start)))
                                     (* 1000 (float-time (time-subtract end loaded)))
                                     (* 1000 (float-time (time-subtract end start)))))
                      (when (eq append-test 'base64)
                        (ignore-errors (base64-encode-string "中"))
                        (goto-char (point-max))
                        (insert "x")
                        (delete-char -1)
                        (set-buffer-modified-p nil)
                        (unless (= (car (internal--buffer-raw-layout)) (point-max))
                          (error "Expected gap at end of file"))
                        (let* ((start (current-time))
                               (failure (condition-case err
                                            (base64-encode-region 1 3)
                                          (error (error-message-string err))))
                               (elapsed (float-time (time-since start))))
                          (unless (equal failure "Multibyte character in data for base64 encoding")
                            (error "Unexpected Base64 result %S" failure))
                          (princ (format "base64 %.3f us, gap %d\n"
                                         (* 1e6 elapsed) (car (internal--buffer-raw-layout))))))
                      (when (eq append-test 'statistics)
                        (buffer-line-statistics)
                        (let* ((warm (current-time))
                               (result (buffer-line-statistics))
                               (count (if (< (float-time (time-since warm)) 0.0001)
                                          10000 5))
                               (start (current-time)))
                          (dotimes (_ count)
                            (setq result (buffer-line-statistics)))
                          (let ((elapsed (float-time (time-since start))))
                            (unless (equal result (list (* mib 16384) 63 63.0))
                              (error "Unexpected line statistics %S" result))
                            (princ (format "statistics %.3f us per query (%d calls)\n"
                                           (/ (* 1000000 elapsed) count) count)))))
                      (when (eq append-test 'compact)
                        (core-benchmark--compact snapshot size row)
                        (set-buffer-modified-p nil))
                      (when (eq append-test 'replace)
                        (let ((at (/ size 2)))
                          (goto-char (+ 2 at))
                          (delete-char 1)
                          (insert "丮")
                          (let* ((start (current-time))
                                 (n (cadr (insert-file-contents path nil nil nil t)))
                                 (ms (* 1000 (float-time (time-since start)))))
                            (unless (and (= n 1) (= (buffer-size) size)
                                         (equal row (cf-emacs-snapshot-text
                                                     (cf-emacs-buffer-snapshot)
                                                     at (+ at (length row)))))
                              (error "Incorrect replacement"))
                            (princ (format "replace %.3f ms\n" ms))))
                        (set-buffer-modified-p nil))
                      (when (and append-test
                                 (not (memq append-test '(compact replace statistics base64))))
                        (when (memq append-test '(growth file))
                          (goto-char (point-max))
                          (insert "x")
                          (delete-char -1)
                          (unless (< (cdr (internal--buffer-raw-layout)) (* 96 1024))
                            (error "Initial gap too large for growth benchmark")))
                        (let* ((file (eq append-test 'file))
                               (growth (or file (eq append-test 'growth)))
                               (payload (cond (file (cf-emacs-snapshot-text
                                                     snapshot 0 (* 1536 (length row))))
                                              (growth (make-string 32768 ?漢))
                                              (t "!")))
                               (middle (or growth (eq append-test 'middle)))
                               (at (if middle (/ size 2) size))
                               (start (current-time))
                               (_move (goto-char (1+ at)))
                               (tick (current-time)))
                          (if file
                              (insert-file-contents path nil 0 (* 96 1024))
                            (insert payload))
                          (princ (format "goto %.3f ms, first %s %.3f ms\n"
                                         (* 1000 (float-time (time-subtract tick start)))
                                         (cond (file "file insertion") (growth "growth")
                                               (middle "middle edit") (t "append"))
                                         (* 1000 (float-time (time-since tick)))))
                          (unless (and (= (buffer-size) (+ size (length payload)))
                                       (= (point) (+ at 1 (if file 0 (length payload))))
                                       (equal row (cf-emacs-snapshot-text
                                                   snapshot (- at (length row)) at))
                                       (equal payload (cf-emacs-snapshot-text
                                                       (cf-emacs-buffer-snapshot)
                                                       at (+ at (length payload))))
                                       (or (not middle)
                                           (let ((end (+ at 1 (length payload))))
                                             (equal row (buffer-substring-no-properties
                                                         end (+ end (length row)))))))
                            (error "Incorrect version after insertion")))
                        (set-buffer-modified-p nil))))
                (kill-buffer buf)))))
      (delete-file path))))

(defun core-benchmark-signature (mib &optional dense)
  "Load MIB MiB of UTF-8 plus BOM, with one CRLF per MiB or per 64 bytes if DENSE."
  (let* ((path (make-temp-file "buffer-signature-"))
         (coding-system-for-write 'utf-8-unix)
         (coding-system-for-read 'utf-8-with-signature)
         (line (if dense (concat "𠀀漢か\u3099한" (make-string 46 ?a) "\r\n")
                 (concat (make-string (1- (ash 1 18)) ?𠀀) "ab\r\n")))
         (rows (if dense (ash 1 14) 1))
         (block (if dense (apply #'concat (make-list rows line)) line))
         (chars (* mib rows (1- (length line)))))
    (unwind-protect
        (progn
          (write-region "\ufeff" nil path nil 'silent)
          (dotimes (_ mib) (write-region block nil path t 'silent))
          (dotimes (_ 3)
            (garbage-collect)
            (with-temp-buffer
              (let* ((start (current-time))
                     (n (cadr (insert-file-contents path)))
                     (elapsed (float-time (time-subtract (current-time) start))))
                (unless (and (= n chars (buffer-size))
                             (eq last-coding-system-used 'utf-8-with-signature-dos)
                             (eq (char-after 1) ?𠀀)
                             (equal (buffer-substring (- (point-max) 3) (point-max))
                                    (if dense "aa\n" "ab\n")))
                  (error "Incorrect signature or line conversion"))
                (princ (format "%d MiB load %.3f ms deferred=%S\n"
                               mib (* 1000 elapsed) (internal--buffer-view-deferred-p)))))))
      (delete-file path))))

(defun core-benchmark-buffer-insert (mib)
  "Insert a live MIB MiB source into three fresh Unicode buffers."
  (let ((path (make-temp-file "buffer-insert-"))
        (row (concat "😀中" (make-string 56 ?x) "\n"))
        (coding-system-for-read 'utf-8-unix)
        (coding-system-for-write 'utf-8-unix))
    (unwind-protect
        (progn
          (with-temp-buffer
            (insert row)
            (dotimes (_ 14) (insert-buffer-substring (current-buffer)))
            (dotimes (_ mib)
              (write-region (point-min) (point-max) path t 'silent)))
          (with-temp-buffer
            (insert-file-contents path)
            (let ((source (current-buffer)) (size (buffer-size)))
              (internal--buffer-snapshot)
              (dotimes (_ 3)
                (with-temp-buffer
                  (insert "前後")
                  (goto-char 2)
                  (internal--buffer-snapshot)
                  (garbage-collect)
                  (let* ((start (current-time))
                         (_copy (insert-buffer-substring source))
                         (elapsed (float-time (time-since start)))
                         (root (internal--snapshot-root)))
                    (unless (and (= (buffer-size) (+ size 2))
                                 (= (position-bytes (point)) (+ 4 (* mib 1048576)))
                                 (eq root (internal--snapshot-restrict root))
                                 (equal row (internal--snapshot-copy-text
                                             root 1 (1+ (length row))))
                                 (equal row (buffer-substring-no-properties
                                             (- (point) (length row)) (point)))
                                 (eq (char-after) ?後))
                      (error "Incorrect buffer insertion"))
                    (princ (format "%d MiB %.3f ms, %d payload bytes copied by Rope\n"
                                   mib (* 1000 elapsed)
                                   (internal--snapshot-copied-bytes root)))))))))
      (delete-file path))))

(defun core-benchmark-buffer-save (&optional mib coding)
  "Time three CODING writes of a published MIB MiB buffer, excluding fsync."
  (setq mib (or mib 16))
  (let ((path (make-temp-file "buffer-save-"))
        (row (concat "😀中" (make-string 56 ?x) "\n"))
        (coding-system-for-write (or coding 'utf-8-unix))
        (write-region-inhibit-fsync t))
    (unwind-protect
        (with-temp-buffer
          (insert row)
          (dotimes (_ 14) (insert-buffer-substring (current-buffer)))
          (dotimes (_ (1- mib))
            (insert-buffer-substring (current-buffer) 1 (1+ (* 16384 (length row)))))
          (cf-emacs-buffer-snapshot)
          (unless (internal--snapshot-root) (error "Missing root"))
          (let* ((one (length (encode-coding-string row coding-system-for-write)))
                 (two (length (encode-coding-string (concat row row) coding-system-for-write)))
                 (expected (+ one (* (1- (* mib 16384)) (- two one)))))
            (dotimes (_ 3)
              (garbage-collect)
              (let ((start (current-time)))
                (write-region (point-min) (point-max) path nil 'silent)
                (let ((ms (* 1000 (float-time (time-since start)))))
                  (unless (= (file-attribute-size (file-attributes path))
                             expected)
                    (error "Incorrect file length"))
                  (princ (format "%d MiB %.3f ms\n" mib ms)))))))
      (delete-file path))))

(defun core-benchmark-small-file (bytes repeats)
  "Report median microseconds per fresh UTF-8 read over five REPEATS batches."
  (let* ((coding-system-for-write 'utf-8-unix)
         (coding-system-for-read 'utf-8-unix)
         (gc-cons-threshold most-positive-fixnum)
         (text (with-temp-buffer
                 (insert "汉𠀀\n")
                 (while (< (buffer-size) (* 3 (/ bytes 8)))
                   (insert-buffer-substring (current-buffer)))
                 (concat (buffer-substring 1 (1+ (* 3 (/ bytes 8))))
                         (make-string (% bytes 8) ?a))))
         (path (make-temp-file "rope-small" nil nil text))
         samples gap)
    (unwind-protect
        (progn
          (dotimes (_ 5)
            (garbage-collect)
            (let ((start (current-time)))
              (dotimes (_ repeats)
                (with-temp-buffer
                  (unless (and (= (length text) (cadr (insert-file-contents path)))
                               (internal--buffer-view-deferred-p))
                    (error "Unexpected file load"))
                  (setq gap (cdr (internal--buffer-raw-layout)))))
              (push (/ (* 1e6 (float-time (time-since start))) repeats) samples)))
          (princ (format "%d bytes %.2f us gap=%d\n"
                         bytes (nth 2 (sort samples #'<)) gap)))
      (delete-file path))))

;;; buffer-load-benchmark.el ends here
