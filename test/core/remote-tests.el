;;; remote-tests.el --- Paged reader integration -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later
(require 'ert)
(require 'cf-emacs-remote)

(defun cf-page-wait ()
  (with-timeout (4 (ert-fail "Page request timed out"))
    (while cf-emacs-remote--pending (accept-process-output nil 0.02)))
  (unless cf-emacs-remote--failure (buffer-string)))

(defmacro cf-page-test (data &rest body)
  (declare (indent 1))
  `(let ((path (make-temp-file "page 中 '$-")) reader)
     (unwind-protect
         (progn
           (let ((coding-system-for-write 'no-conversion))
             (write-region ,data nil path nil 'silent))
           ,@body)
       (when (buffer-live-p reader) (kill-buffer reader))
       (delete-file path))))

(ert-deftest cf-page-capabilities ()
  (with-temp-buffer
    (setq cf-emacs-remote--protocol 'opening cf-emacs-remote--pending 0)
    (dolist (bad '("CAPS 1\n" "CAPS 2 SAVE\n" "ER1 0 4 0 4\ntest"))
      (should-error (cf-emacs-remote--receive bad)))
    (mapc (lambda (byte) (cf-emacs-remote--receive (string byte)))
          "CAPS 2 find save future-1\nER1 0 4 0 4\ntest")
    ;; An unsolicited save flag does not turn a reader into a writer.
    (should (equal (cf-emacs-remote-capabilities) '(page range cache edit find)))
    (should (equal (buffer-string) "test"))
    (should (= 1 cf-emacs-remote--revision))
    (cf-emacs-remote--stop)
    (should-not (cf-emacs-remote-capabilities))))

(ert-deftest cf-page-legacy-reader ()
  (skip-unless (executable-find "python3"))
  (cf-page-test "abc"
    (let* ((cf-emacs-remote-serial-hosts '("legacy"))
           (script "import sys
r=sys.stdin.buffer
version,n=r.readline().split()
if version==b'ER2': sys.exit(1)
assert version==b'ER1' and sys.argv[1]=='--stdio'
r.read(int(n))
for line in r:
    assert line==b'P 0\\n'
    sys.stdout.buffer.write(b'ER1 0 3 0 3\\nabc')
    sys.stdout.buffer.flush()")
           (command (list "python3" "-I" "-c" script "--edit"))
           draft)
      (unwind-protect
          (progn
            (setq reader (cf-emacs-remote--open command path 0 "legacy" path "legacy"))
            (with-current-buffer reader
              (should cf-emacs-remote--ticket)
              (should (equal "abc" (cf-page-wait)))
              (should-not (gethash "legacy" cf-emacs-remote--queues))
              (should (equal '(page) (cf-emacs-remote-capabilities)))
              (cf-emacs-remote-goto 0)
              (should (equal "abc" (cf-page-wait)))
              (setq draft (cf-emacs-remote-edit))
              (cf-emacs-remote-find "b")
              (should (= 2 (point)))
              (should-error (cf-emacs-remote-width 2) :type 'user-error)
              (should-error (cf-emacs-remote-find "missing") :type 'user-error)
              (should-error (cf-emacs-remote-find-backward "missing") :type 'user-error)
              (with-current-buffer draft
                (insert "local")
                (should-error (cf-emacs-remote-sync) :type 'user-error)
                (should-error (cf-emacs-remote-review-save) :type 'user-error)
                (should (cf-emacs-remote--attached-p)))
              (should (process-live-p cf-emacs-remote--process))
              ;; A fresh connection must discover an upgraded helper.
              (setq cf-emacs-remote--command
                    (list (expand-file-name "emacs-remote" exec-directory) "--edit"))
              (cf-emacs-remote-refresh)
              (should (equal "abc" (cf-page-wait)))
              (should cf-emacs-remote--reused)
              (should (memq 'save (cf-emacs-remote-capabilities)))
              (should (equal "localabc" (with-current-buffer draft (buffer-string))))))
        (when (buffer-live-p draft) (kill-buffer draft))))))

(ert-deftest cf-page-no-protocol-replay ()
  (skip-unless (executable-find "python3"))
  (cf-page-test "x"
    (dolist (reply '("C" "CAPS 2 find\\n" "CAPS 2\\nER1 0 1 0 1\\n"))
      (let ((script (format "import sys
assert sys.stdin.buffer.readline().startswith(b'ER2 '), 'unexpected retry'
sys.stdout.write('%s')
sys.exit(1)" reply))
            (calls 0)
            (launch (symbol-function 'make-process)))
        (cl-letf (((symbol-function 'make-process)
                   (lambda (&rest args)
                     (when (equal (plist-get args :name) "page-reader") (cl-incf calls))
                     (apply launch args))))
          (setq reader (cf-emacs-remote--open (list "python3" "-I" "-c" script) path 0 "partial"))
          (with-current-buffer reader
            (should-not (cf-page-wait))
            (should (equal calls 1)))
          (kill-buffer reader))))))

(ert-deftest cf-page-file-search ()
  ;; Split the match and its first scalar across the 256 KiB scan block.
  (let* ((start (- (* 8 32768) 2))
         (prefix (make-string start ?x))
         (needle "😀中\0\n")
         (text (concat prefix needle "ababa" needle))
         draft)
    (cf-page-test (encode-coding-string text 'utf-8-unix)
      (unwind-protect
          (progn
            (setq reader (cf-emacs-view-large-file path))
            (with-current-buffer reader
              (should (cf-page-wait))
              (setq draft (cf-emacs-remote-edit))
              (should-error (cf-emacs-remote-find "") :type 'user-error)
              (should-error (cf-emacs-remote-find (make-string 1025 ?😀)) :type 'user-error)
              (cf-emacs-remote-find "ABA")
              (should (cf-page-wait))
              (should (= 1 cf-emacs-remote--revision))
              (with-current-buffer draft (should (cf-emacs-remote--attached-p)))
              (cf-emacs-remote-find needle)
              (should-error (cf-emacs-remote-next) :type 'user-error)
              (should (equal (cf-page-wait) (substring text (* 7 32768))))
              (should (= 7 cf-emacs-remote--page))
              (should (= 2 cf-emacs-remote--width))
              (should (= start cf-emacs-remote--hit))
              (should (looking-at-p (regexp-quote needle)))
              (should (= (+ (point) (length needle)) (overlay-end cf-emacs-remote--highlight)))
              (with-current-buffer draft (should-not (cf-emacs-remote--attached-p)))
              (cf-emacs-remote-find-next)
              (should (cf-page-wait))
              (should (= 7 cf-emacs-remote--page))
              (should (= 2 cf-emacs-remote--revision))
              (should (looking-at-p (regexp-quote needle)))
              (cf-emacs-remote-find "aba")
              (should (cf-page-wait))
              (should-not cf-emacs-remote--hit)
              (cf-emacs-remote-find "aba" t)
              (should (cf-page-wait))
              (should (= (point) 5))
              (cf-emacs-remote-find-next)
              (should (cf-page-wait))
              (should (= (point) 7))
              (should (= 3 cf-emacs-remote--revision))
              (cf-emacs-remote-goto 0)
              (should (cf-page-wait))
              (should-not cf-emacs-remote--highlight)
              (should-error (cf-emacs-remote-find-next) :type 'user-error)))
        (when (buffer-live-p draft) (kill-buffer draft))))))

(ert-deftest cf-page-search-local ()
  (cf-page-test (encode-coding-string "中😀😀😀尾" 'utf-8-unix)
    (setq reader (cf-emacs-view-large-file path))
    (with-current-buffer reader
      (should (cf-page-wait))
      (let ((draft (cf-emacs-remote-edit)))
        (unwind-protect
            (progn
              (with-current-buffer draft (insert "edit") (cf-emacs-remote-sync))
              (should (cf-page-wait))
              (cl-letf (((symbol-function 'internal--process-send-frame)
                         (lambda (&rest _) (ert-fail "Unexpected network round trip"))))
                (cf-emacs-remote-find "😀😀")
                (should (= 2 (point)))
                (cf-emacs-remote-find-next)
                (should (= 3 (point)))
                (cf-emacs-remote-find-previous)
                (should (= 2 (point)))
                (cf-emacs-remote-find-backward "😀😀" t)
                (should (= 3 (point)))
                (should (= 2 cf-emacs-remote--revision))
                (should (equal "edit中😀😀😀尾" cf-emacs-remote--head))
                (with-current-buffer draft (should (cf-emacs-remote--attached-p))))
              (with-current-buffer draft (insert "!") (cf-emacs-remote-sync))
              (should (cf-page-wait))
              (should (= 3 cf-emacs-remote--revision)))
          (kill-buffer draft))))))

(ert-deftest cf-page-search-backward ()
  ;; Reverse scan starts at EOF.  Its first block ends inside an emoji.
  (let* ((needle "中😀\0\n")
         (prefix (concat "aba" (make-string 32763 ?x)))
         (tail (make-string (- 262144 4) ?x))
         (data (concat prefix needle tail)))
    (cf-page-test (encode-coding-string data 'utf-8-unix)
      (setq reader (cf-emacs-view-large-file path))
      (with-current-buffer reader
        (should (cf-page-wait))
        (cf-emacs-remote-find-backward needle t)
        (should (eq cf-emacs-remote--pending 'find))
        (should (cf-page-wait))
        (should (= 32766 cf-emacs-remote--hit))
        (should (= 2 cf-emacs-remote--width))
        (should (looking-at-p (regexp-quote needle)))
        (cf-emacs-remote-find-previous)
        (should (cf-page-wait))
        (should-not cf-emacs-remote--hit)
        (cf-emacs-remote-goto 8)
        (should (cf-page-wait))
        (cf-emacs-remote-find-backward "aba")
        (should (cf-page-wait))
        (should (= 0 cf-emacs-remote--hit))
        (should (= 1 (point)))
        (cf-emacs-remote-find-previous)
        (should (cf-page-wait))
        (should-not cf-emacs-remote--hit)))))

(ert-deftest cf-page-search-cancel ()
  (cf-page-test "abc"
    (setq reader (cf-emacs-view-large-file path))
    (with-current-buffer reader
      (should (cf-page-wait))
      (let ((proc cf-emacs-remote--process))
        (cf-emacs-remote-find "absent")
        (cf-emacs-remote-cancel-find)
        (should-not (process-live-p proc))
        (should (equal "abc" (buffer-string)))
        (cf-emacs-remote-refresh)
        (should (equal "abc" (cf-page-wait)))))))

(ert-deftest cf-page-search-framing ()
  (with-temp-buffer
    (setq cf-emacs-remote--size 4 cf-emacs-remote--pending 'find
          cf-emacs-remote--query "bc" cf-emacs-remote--from 1)
    (let ((cf-emacs-remote--backward t))
      (should-error (cf-emacs-remote--receive "HIT 0\n")))
    (should-error (cf-emacs-remote--receive "HIT 0\n"))
    (should-error (cf-emacs-remote--receive "HIT 3\n"))
    (should-error (cf-emacs-remote--receive "MISS\nx"))
    (mapc (lambda (byte) (cf-emacs-remote--receive (string byte)))
          "HIT 1\nER1 0 4 0 4\nabcd")
    (should (equal "abcd" (buffer-string)))
    (should (= 2 (point)))
    (setq cf-emacs-remote--pending 'find)
    (should-error (cf-emacs-remote--receive "HIT 1\nER1 0 4 0 4\naXXd"))
    (should (equal "abcd" (buffer-string)))))

(ert-deftest cf-page-boundaries ()
  (should (cf-emacs-capability-p 'paged-file))
  (dolist (split '(1 2 3))
    (let* ((text (concat "\ufeff" (make-string (- 32768 split 3) ?x)
                         "😀中\n\0\r\n" (make-string 32768 ?y) "e\u0301"))
           (bytes (encode-coding-string text 'utf-8-unix)))
      (cf-page-test bytes
        (setq reader (cf-emacs-view-large-file path))
        (with-current-buffer reader
          (should-error (cf-emacs-remote-next) :type 'user-error)
          (let ((first (cf-page-wait)) (proc cf-emacs-remote--process))
            (should (= cf-emacs-remote--size (length bytes)))
            (should-not buffer-file-name)
            (should buffer-read-only)
            (should (eq buffer-undo-list t))
            (should-error (cf-emacs-remote-previous))
            (cf-emacs-remote-goto 2)
            (let ((last (cf-page-wait)))
              (should-error (cf-emacs-remote-next))
              (cf-emacs-remote-previous)
              (should (equal bytes (encode-coding-string
                                    (concat first (cf-page-wait) last) 'utf-8-unix)))
              (should (= cf-emacs-remote--start (- 32768 split)))
              (should (= (char-after (point-min)) ?😀))
              (should-not (buffer-modified-p)))
            (kill-buffer reader)
            (should-not (process-live-p proc))))))))

(defun cf-page-wait-for-change (text)
  ;; No further request or local polling of the file from the editor.
  (with-timeout (6 (ert-fail "No idle file invalidation"))
    (while cf-emacs-remote--process (accept-process-output nil 0.02)))
  (should (string-match-p "changed" cf-emacs-remote--failure))
  (should (equal text (buffer-string)))
  (should-not (buffer-modified-p))
  (should-not cf-emacs-remote--pending))

(ert-deftest cf-page-revalidate ()
  (let ((first (make-string 32768 ?x)))
    (cf-page-test (concat first "tail")
      (setq reader (cf-emacs-view-large-file path))
      (with-current-buffer reader
        (should (equal first (cf-page-wait)))
        (should-not cf-emacs-remote--reused)
        (cf-emacs-remote-next)
        (should (equal "tail" (cf-page-wait)))
        (cf-emacs-remote-previous)
        (should (equal first (cf-page-wait)))
        (should cf-emacs-remote--reused)
        ;; A replacement invalidates the descriptor even on a cache hit.
        (rename-file (make-temp-file "new" nil nil (concat first "changed")) path t)
        (cf-page-wait-for-change first)
        (cf-emacs-remote-refresh)
        (should (equal first (cf-page-wait)))
        (should cf-emacs-remote--reused)
        (should (= cf-emacs-remote--size 32775))
        (cf-emacs-remote-next)
        (should (equal "changed" (cf-page-wait)))
        (should-not cf-emacs-remote--reused)
        (write-region "short" nil path nil 'silent)
        (cf-emacs-remote-refresh)
        (should-not (cf-page-wait))
        (should (equal "changed" (buffer-string)))
        (cf-emacs-remote-refresh t)
        (should (equal "short" (cf-page-wait)))
        (should-not cf-emacs-remote--reused)))))

(ert-deftest cf-page-draft-sync ()
  (let* ((base "中😀\0abc\r\n")
         (bytes (encode-coding-string base 'utf-8-unix))
         draft)
    (cf-page-test bytes
      (unwind-protect
          (progn
            (setq reader (cf-emacs-view-large-file path))
            (with-current-buffer reader
              (should (equal (cf-page-wait) base))
              (cf-emacs-remote-goto 0)
              (should (equal (cf-page-wait) base))
              (should cf-emacs-remote--reused)
              (setq draft (cf-emacs-remote-edit))
              (should (eq draft (cf-emacs-remote-edit))))
            (with-current-buffer draft
              (should-not buffer-file-name)
              (should-not (buffer-modified-p))
              (should-error (cf-emacs-remote-sync) :type 'user-error)
              (forward-char 2)
              (insert "好\0")
              (undo-boundary)
              (cf-emacs-remote-sync)
              (insert "!")
              (should-error (cf-emacs-remote-sync) :type 'user-error))
            (with-current-buffer reader
              (should-error (cf-emacs-remote-refresh) :type 'user-error)
              (should (equal (cf-page-wait) base))
              (should (= cf-emacs-remote--revision 3))
              (should (equal cf-emacs-remote--head "中😀好\0\0abc\r\n")))
            (with-current-buffer draft
              (should (equal (buffer-string) "中😀好\0!\0abc\r\n"))
              (should (buffer-modified-p))
              (cf-emacs-remote-sync))
            (with-current-buffer reader
              (should (equal (cf-page-wait) base))
              (should (equal cf-emacs-remote--head "中😀好\0!\0abc\r\n")))
            (with-current-buffer draft
              (undo-boundary)
              (undo-only)
              (should (equal (buffer-string) "中😀好\0\0abc\r\n"))
              (cf-emacs-remote-sync))
            (with-current-buffer reader
              (should (equal (cf-page-wait) base))
              (should (= cf-emacs-remote--revision 5))
              (should (equal cf-emacs-remote--head "中😀好\0\0abc\r\n"))
              (cf-emacs-remote-refresh)
              (should (equal (cf-page-wait) base))
              (should (equal cf-emacs-remote--head base)))
            (with-current-buffer draft
              (should-error (cf-emacs-remote-sync) :type 'user-error)
              (should (buffer-modified-p))
              (should (equal (buffer-string) "中😀好\0\0abc\r\n")))
            (with-temp-buffer
              (set-buffer-multibyte nil)
              (insert-file-contents-literally path)
              (should (equal bytes (buffer-string)))))
        (when (buffer-live-p draft) (kill-buffer draft))))))

(ert-deftest cf-page-draft-stale ()
  (cf-page-test "old"
    (setq reader (cf-emacs-view-large-file path))
    (with-current-buffer reader
      (should (equal (cf-page-wait) "old"))
      (let ((draft (cf-emacs-remote-edit)))
        (unwind-protect
            (progn
              (with-current-buffer draft (insert "new"))
              (write-region "external" nil path nil 'silent)
              (cf-page-wait-for-change "old")
              (with-current-buffer draft
                (should (buffer-modified-p))
                (should (equal (buffer-string) "newold"))
                (should-error (cf-emacs-remote-sync) :type 'user-error)))
          (kill-buffer draft))))))

(ert-deftest cf-page-draft-ack ()
  (with-temp-buffer
    (setq cf-emacs-remote--pending 'edit cf-emacs-remote--head "old"
          cf-emacs-remote--revision 1 cf-emacs-remote--sent '("EDIT 2 abc\n" . "new"))
    (cf-emacs-remote--receive "EDIT ")
    (should-error (cf-emacs-remote--receive "2 xyz\n"))
    (should (equal cf-emacs-remote--head "old"))
    (should (= cf-emacs-remote--revision 1))
    (setq cf-emacs-remote--input "")
    (cf-emacs-remote--receive "EDIT 2 a")
    (cf-emacs-remote--receive "bc\n")
    (should (equal cf-emacs-remote--head "new"))
    (should (= cf-emacs-remote--revision 2))))

(ert-deftest cf-page-draft-boundaries ()
  (let ((old (make-string 32768 ?a)))
    (should (string-suffix-p " 1 32768 32768 1\na"
                             (cf-emacs-remote--edit-frame old (concat old "a") 1)))
    (should (string-suffix-p " 2 32767 32768 0\n"
                             (cf-emacs-remote--edit-frame old (substring old 1) 2)))
    (cf-page-test old
      (setq reader (cf-emacs-view-large-file path))
      (with-current-buffer reader
        (should (equal old (cf-page-wait)))
        (let ((draft (cf-emacs-remote-edit)))
          (unwind-protect
              (progn
                (with-current-buffer draft
                  (insert "😀" (make-string 262141 ?b))
                  (should-error (cf-emacs-remote-sync) :type 'user-error)
                  (delete-char -1)
                  (cf-emacs-remote-sync))
                (should (equal old (cf-page-wait)))
                (should (equal cf-emacs-remote--head (concat "😀" (make-string 262140 ?b) old)))
                (with-current-buffer draft
                  (erase-buffer)
                  (cf-emacs-remote-sync))
                (should (equal old (cf-page-wait)))
                (should (equal cf-emacs-remote--head "")))
            (kill-buffer draft)))))))

(ert-deftest cf-page-range-navigation ()
  (let* ((first (make-string 32767 ?x))
         (second (concat "😀" (make-string 32765 ?y)))
         (text (concat first second "tail")))
    (cf-page-test (encode-coding-string text 'utf-8-unix)
      (setq reader (cf-emacs-view-large-file path))
      (with-current-buffer reader
        (should (equal (cf-page-wait) first))
        (dolist (width '(0 -1 1.5 9))
          (should-error (cf-emacs-remote-width width) :type 'user-error))
        (cf-emacs-remote-width 2)
        (should (equal (cf-page-wait) (concat first second)))
        (should-not cf-emacs-remote--reused)
        (should (equal (cf-emacs-remote--page-label) "Pages 0-1"))
        (cf-emacs-remote-next)
        (should (equal (cf-page-wait) "tail"))
        (should (= cf-emacs-remote--page 2))
        (should-error (cf-emacs-remote-next) :type 'user-error)
        (cf-emacs-remote-previous)
        (should (equal (cf-page-wait) (concat first second)))
        (should cf-emacs-remote--reused)
        (cf-emacs-remote-width 1)
        (should (equal (cf-page-wait) first))
        (should cf-emacs-remote--reused)
        (cf-emacs-remote-goto 1 8)
        (should (equal (cf-page-wait) (concat second "tail")))
        (should (= cf-emacs-remote--start 32767))
        (should cf-emacs-remote--reused)
        (should (= (length cf-emacs-remote--cache) 3))
        (cf-emacs-remote-refresh)
        (should (equal (cf-page-wait) (concat second "tail")))
        (should cf-emacs-remote--reused)))))

(ert-deftest cf-page-cross-boundary-edit ()
  (let* ((left (make-string 32767 ?l))
         (right (make-string 32767 ?r))
         (source (concat left "\r\n" right))
         (edited (concat left "😀中" right)))
    (cf-page-test source
      (setq reader (cf-emacs-view-large-file path))
      (with-current-buffer reader
        (should (cf-page-wait))
        (cf-emacs-remote-width 2)
        (should (equal (cf-page-wait) source))
        (let ((draft (cf-emacs-remote-edit)))
          (unwind-protect
              (progn
                (with-current-buffer draft
                  (goto-char 32768)
                  (delete-char 2)
                  (insert "😀中")
                  (undo-boundary)
                  (cf-emacs-remote-sync))
                (should (equal (cf-page-wait) source))
                (should (equal cf-emacs-remote--head edited))
                (with-current-buffer draft
                  (undo-only)
                  (should (equal (buffer-string) source))
                  (cf-emacs-remote-sync))
                (should (equal (cf-page-wait) source))
                (should (equal cf-emacs-remote--head source))
                (with-current-buffer draft
                  (erase-buffer)
                  (insert edited))
                (write-region "changed" nil path nil 'silent)
                (cf-page-wait-for-change source)
                (with-current-buffer draft
                  (should-error (cf-emacs-remote-sync) :type 'user-error)
                  (should (equal (buffer-string) edited))))
            (kill-buffer draft)))))))

(ert-deftest cf-page-sparse-sync ()
  (let* ((middle (make-string 262140 ?x))
         (source (concat "ab" middle "cd"))
         (changed (concat "a😀" middle "中d"))
         (send (symbol-function 'internal--process-send-page-edit))
         frame draft save)
    (cf-page-test source
      (unwind-protect
          (progn
            (setq reader (cf-emacs-view-large-file path 0 t))
            (with-current-buffer reader
              (should (cf-page-wait))
              (cf-emacs-remote-width 8)
              (should (equal source (cf-page-wait)))
              (setq draft (cf-emacs-remote-edit)))
            (with-current-buffer draft
              (erase-buffer)
              (insert changed)
              (cl-letf (((symbol-function 'internal--process-send-page-edit)
                         (lambda (process bytes)
                           (setq frame bytes)
                           (funcall send process bytes))))
                (cf-emacs-remote-sync)))
            (should-not (multibyte-string-p frame))
            (should (= 105 (length frame)))
            (should (string-suffix-p
                     (encode-coding-string " 2 B 2 29\n1 2 4\n😀262142 262143 3\n中" 'utf-8-unix)
                     frame))
            (with-current-buffer reader
              (should (cf-page-wait))
              (should (= 3 cf-emacs-remote--revision))
              (should (equal changed cf-emacs-remote--head)))
            (should (equal source (cf-page-disk path)))
            (setq save (with-current-buffer draft (cf-emacs-remote-review-save)))
            (with-current-buffer save (cf-emacs-remote-approve-save))
            (with-current-buffer reader (cf-page-wait) (should cf-emacs-remote--saved))
            (should (equal (encode-coding-string changed 'utf-8-unix) (cf-page-disk path))))
        (dolist (b (list draft save))
          (when (buffer-live-p b) (kill-buffer b)))))))

(ert-deftest cf-page-sync-multibyte-runs ()
  ;; Offset headers count scalars.  Payload lengths count bytes,
  ;; including NUL and embedded record-looking text.
  (let* ((span (make-string 12000 ?中))
         (old (concat "😀a" span "b" span "c" span "d!"))
         (new (concat "😀A" span "\0\n" span "1 2 3\n" span "😀!"))
         (frame (cf-emacs-remote--edit-frame old new 42)))
    (should-not (multibyte-string-p frame))
    (should (string-suffix-p
             (encode-coding-string
              "1 2 1\nA12002 12003 2\n\0\n24003 24004 6\n1 2 3\n36004 36005 4\n😀"
              'utf-8-unix)
             frame))
    (with-temp-buffer
      (insert "前" old "后")
      (goto-char 17000)
      (insert "移")
      (delete-char -1)
      (narrow-to-region 2 (1- (point-max)))
      (should (equal (internal--region-changes new)
                     '([1 2 1 2] [12002 12003 12002 12004]
                       [24003 24004 24004 24010] [36004 36005 36010 36011]))))))

(ert-deftest cf-page-sync-fallback ()
  (let* ((middle (make-string 400 ?x))
         (source (concat "a" middle "b"))
         (changed (concat "A" middle "B")))
    (cl-letf (((symbol-function 'internal--region-changes) (lambda (_) t)))
      (should (string-suffix-p (concat " 1 0 402 402\n" changed)
                               (cf-emacs-remote--edit-frame source changed 1))))
    ;; Many tiny changes would cost more than one replacement.
    (let ((a (apply #'concat (make-list 150 "ax")))
          (b (apply #'concat (make-list 150 "bx"))))
      (should (string-suffix-p (concat " 1 0 299 299\n" (substring b 0 -1))
                               (cf-emacs-remote--edit-frame a b 1))))))

(ert-deftest cf-page-eight-page-draft ()
  ;; Both outer boundaries split different four-byte scalars.  Replace
  ;; the whole range, exercising multiple asynchronous writes in one edit.
  (let* ((prefix (make-string 32765 ?a))
         (range (concat "😀" (make-string (- (* 8 32768) 2) ?b)))
         (source (concat prefix range "😀tail"))
         (replacement (make-string (* 8 32768) ?c)))
    (cf-page-test (encode-coding-string source 'utf-8-unix)
      (setq reader (cf-emacs-view-large-file path 1))
      (with-current-buffer reader
        (should (cf-page-wait))
        (cf-emacs-remote-width 8)
        (should (equal (cf-page-wait) range))
        (should (= cf-emacs-remote--start 32765))
        (let ((draft (cf-emacs-remote-edit)))
          (unwind-protect
              (progn
                (with-current-buffer draft
                  (erase-buffer)
                  (insert replacement)
                  (cf-emacs-remote-sync))
                (should (equal (cf-page-wait) range))
                (should (equal cf-emacs-remote--head replacement))
                (cf-emacs-remote-next)
                (should (equal (cf-page-wait) "😀tail"))
                (with-current-buffer draft
                  (should-not (cf-emacs-remote--attached-p))
                  (should (equal (buffer-string) replacement))))
            (kill-buffer draft)))))))

(defun cf-page-disk (path)
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally path)
    (buffer-string)))

(ert-deftest cf-page-reviewed-save ()
  (dolist (typing '(nil t))
    (let* ((prefix (make-string 32767 ?p))
           (middle (concat "😀" (make-string 65533 ?m)))
           (tail (concat (make-string 70000 0) "tail"))
           (original (encode-coding-string (concat prefix middle tail) 'utf-8-unix))
           (replacement "中\0\r\n")
           draft review)
      (cf-page-test original
        (unwind-protect
            (progn
              (set-file-modes path #o640)
              (setq reader (cf-emacs-view-large-file path 1 t))
              (with-current-buffer reader
                (should (cf-page-wait))
                (cf-emacs-remote-width 2)
                (should (equal (cf-page-wait) middle))
                (setq draft (cf-emacs-remote-edit)))
              (with-current-buffer draft
                (erase-buffer)
                (insert replacement)
                (should-error (cf-emacs-remote-review-save) :type 'user-error)
                (cf-emacs-remote-sync))
              (with-current-buffer reader (should (cf-page-wait)))
              (setq review (with-current-buffer draft (cf-emacs-remote-review-save)))
              (with-current-buffer review
                (should buffer-read-only)
                (should (search-forward "File bytes [32767, 98304)" nil t))
                (should (search-forward "中" nil t))
                (should (equal (cf-page-disk path) original))
                (cf-emacs-remote-approve-save)
                (should-error (cf-emacs-remote-approve-save) :type 'user-error))
              (when typing (with-current-buffer draft (insert "more")))
              (with-current-buffer reader
                (cf-page-wait)
                (should-not cf-emacs-remote--failure)
                (should cf-emacs-remote--saved)
                (should-not cf-emacs-remote--process))
              (should (= (file-modes path) #o640))
              (should (equal (cf-page-disk path)
                             (encode-coding-string (concat prefix replacement tail) 'utf-8-unix)))
              (with-current-buffer draft
                (should-not (cf-emacs-remote--attached-p))
                (should (eq (buffer-modified-p) typing))
                (should (equal (buffer-string) (concat replacement (if typing "more" "")))))
              (with-current-buffer reader
                (cf-emacs-remote-refresh)
                (should (string-prefix-p replacement (cf-page-wait)))))
          (dolist (buf (list draft review)) (when (buffer-live-p buf) (kill-buffer buf))))))))

(ert-deftest cf-page-review-guards ()
  (dolist (case '(readonly cancel review-edit draft-edit stale link))
    (cf-page-test "abc"
      (let (draft review link)
        (unwind-protect
            (progn
              (when (eq case 'link)
                (setq link (concat path ".link"))
                (make-symbolic-link path link))
              (setq reader (cf-emacs-view-large-file (or link path) 0 (not (eq case 'readonly))))
              (with-current-buffer reader
                (should (cf-page-wait))
                (setq draft (cf-emacs-remote-edit)))
              (with-current-buffer draft (insert "x") (cf-emacs-remote-sync))
              (with-current-buffer reader (should (cf-page-wait)))
              (if (eq case 'readonly)
                  (with-current-buffer draft
                    (should-error (cf-emacs-remote-review-save) :type 'user-error))
                (setq review (with-current-buffer draft (cf-emacs-remote-review-save)))
                (pcase case
                  ('cancel (with-current-buffer review
                             (cf-emacs-remote-cancel-save)
                             (should-error (cf-emacs-remote-approve-save) :type 'user-error)))
                  ('review-edit (with-current-buffer review (let ((inhibit-read-only t)) (insert "x"))))
                  ('draft-edit (with-current-buffer draft (insert "more")))
                  ('stale
                   (write-region "external" nil path nil 'silent)
                   (with-current-buffer reader (cf-page-wait-for-change "abc")))
                  ('link
                   (with-current-buffer review (cf-emacs-remote-approve-save))
                   (with-current-buffer reader
                     (should-not (cf-page-wait))
                     (should (string-match-p "Unsafe" cf-emacs-remote--failure)))
                   (should (file-symlink-p link))))
                (when (memq case '(review-edit draft-edit stale))
                  (with-current-buffer review
                    (should-error (cf-emacs-remote-approve-save) :type 'user-error))))
              (should (equal (cf-page-disk path) (if (eq case 'stale) "external" "abc")))
              (with-current-buffer draft (should (buffer-modified-p))))
          (when link (delete-file link))
          (dolist (buf (list draft review)) (when (buffer-live-p buf) (kill-buffer buf))))))))

(ert-deftest cf-page-save-missing-ack ()
  (cf-page-test "abc"
    (setq reader (cf-emacs-view-large-file path 0 t))
    (with-current-buffer reader
      (should (cf-page-wait))
      (let ((draft (cf-emacs-remote-edit)) review)
        (unwind-protect
            (progn
              (with-current-buffer draft (insert "x") (cf-emacs-remote-sync))
              (should (cf-page-wait))
              (setq review (with-current-buffer draft (cf-emacs-remote-review-save)))
              ;; Drop the save request before delivery.  The client must
              ;; also handle a lost reply after rename the same way.
              (cl-letf (((symbol-function 'internal--process-send-frame)
                         (lambda (_proc _frame) nil)))
                (with-current-buffer review (cf-emacs-remote-approve-save)))
              (cf-emacs-remote--receive "SAVED ")
              (cf-emacs-remote--stop)
              (should-not cf-emacs-remote--saved)
              (with-current-buffer draft
                (should (buffer-modified-p))
                (should (string-match-p "unconfirmed" (cf-emacs-remote--draft-header)))))
          (when (buffer-live-p review) (kill-buffer review))
          (kill-buffer draft))))))

(ert-deftest cf-page-diff-readonly ()
  (with-temp-buffer
    (buffer-enable-undo)
    (insert "xa😀bcdey")
    (narrow-to-region 2 8)
    (goto-char 4)
    (let ((tick (buffer-chars-modified-tick))
          (undo buffer-undo-list)
          (buffer-read-only t)
          (before-change-functions (list (lambda (&rest _) (ert-fail "Unexpected change")))))
      (should (equal (internal--region-changes "a中bcdx") '([1 2 1 2] [5 6 5 6])))
      (should (equal (internal--region-changes "") '([0 6 0 0])))
      (should-not (internal--region-changes "a😀bcde"))
      (should (= tick (buffer-chars-modified-tick)))
      (should (eq undo buffer-undo-list))
      (should (= 4 (point)))
      (should (equal (buffer-string) "a😀bcde"))))
  (with-temp-buffer
    (should (equal (internal--region-changes "😀") '([0 0 0 1])))
    (should-not (internal--region-changes ""))
    (should-error (internal--region-changes (make-string 294913 32)))))

(defun cf-page-peer-command (body)
  (list "python3" "-I" "-c"
        (concat "import json,sys\n"
                "def ask(*args):\n"
                "    print(json.dumps(args),flush=True)\n"
                "    return json.loads(sys.stdin.buffer.readline())\n"
                body)))

(ert-deftest cf-page-peer-concurrent ()
  (skip-unless (executable-find "python3"))
  (should (cf-emacs-capability-p 'page-peer))
  (cf-page-test "a-b-c-d-e"
    (let (draft proc review)
      (unwind-protect
          (progn
            (setq reader (cf-emacs-view-large-file path 0 t))
            (with-current-buffer reader
              (should (cf-page-wait))
              (setq draft (cf-emacs-remote-edit)))
            (with-current-buffer draft
              (should (eq (key-binding (kbd "C-c C-p")) #'cf-emacs-remote-peer))
              (insert "!")
              (setq proc
                    (cf-emacs-remote-peer
                     (cf-page-peer-command
                      "ask(0,'hello',1)
assert ask(1,'read',0,0,2)[4]=='!a'
ask(2,'edit',0,[[1,2,'AA'],[5,6,'X']])
ask(3,'edit',1,[[10,11,'E']])
ask(4,'submit',2)")
                     nil (lambda (result) (setq review result))))
              (search-forward "b-c")
              (replace-match "中😀-Y")
              (let ((at (point)))
                (with-timeout (5 (ert-fail "No peer proposal"))
                  (while (not review) (accept-process-output nil 0.02)))
                (should (= (point) at)))
              (should (equal (buffer-string) "!a-中😀-Y-d-e")))
            (should (buffer-live-p review))
            (with-current-buffer review
              (should (string-match-p "Conflict" (buffer-string)))
              (should (equal (cf-emacs-snapshot-text (cf-emacs-review-snapshot))
                             "!AA-中😀-Y-d-E"))
              (cf-emacs-review-next)
              (cf-emacs-review-toggle)
              (should (= 3 (cf-emacs-review-apply))))
            (with-current-buffer draft
              (should (equal (buffer-string) "!AA-中😀-X-d-E"))
              (undo-only 1)
              (should (equal (buffer-string) "!a-中😀-Y-d-e")))
            (with-current-buffer reader
              (should (= 1 cf-emacs-remote--revision))
              (should-not cf-emacs-remote--pending))
            (should (equal (cf-page-disk path) "a-b-c-d-e")))
        (when (and proc (process-live-p proc)) (delete-process proc))
        (dolist (b (list draft review))
          (when (buffer-live-p b) (kill-buffer b)))))))

(ert-deftest cf-page-peer-repeated-text ()
  ;; Deleting any one of the four letters produces "aaa".  Preserve
  ;; the actual deletion at offset zero when the user edits that letter.
  (require 'cf-emacs-page-peer)
  (cf-page-test "aaaa"
    (let (draft peer review)
      (unwind-protect
          (progn
            (setq reader (cf-emacs-view-large-file path))
            (with-current-buffer reader
              (should (cf-page-wait))
              (setq draft (cf-emacs-remote-edit)))
            (with-current-buffer draft
              (setq peer (cf-emacs-peer-open "repeat"))
              (cf-emacs-peer-edit peer 0 [[0 1 ""]])
              (delete-char 1)
              (insert "X")
              (save-restriction
                (narrow-to-region 1 3)
                (should-error (cf-emacs-page-peer--review peer 1) :type 'user-error))
              (setq review (cf-emacs-page-peer--review peer 1)))
            (with-current-buffer review
              (should (string-match-p "Conflict" (buffer-string)))
              (should-error (cf-emacs-review-apply) :type 'user-error)
              (cf-emacs-review-toggle)
              (should (= 1 (cf-emacs-review-apply))))
            (should (equal (with-current-buffer draft (buffer-string)) "aaa")))
        (when peer (cf-emacs-peer-close peer))
        (dolist (b (list draft review))
          (when (buffer-live-p b) (kill-buffer b)))))))

(ert-deftest cf-page-peer-multi-detach ()
  (skip-unless (executable-find "python3"))
  (cf-page-test "abcd"
    (let (other first second proc results)
      (unwind-protect
          (progn
            (setq reader (cf-emacs-view-large-file path)
                  other (cf-emacs-view-large-file path))
            (with-current-buffer reader
              (should (cf-page-wait))
              (setq first (cf-emacs-remote-edit)))
            (with-current-buffer other
              (should (cf-page-wait))
              (setq second (cf-emacs-remote-edit)))
            (setq proc
                  (cf-emacs-remote-peer
                   (cf-page-peer-command
                    "ask(0,'hello',2)
ask(1,'batch',[[0,'edit',0,[[0,1,'A']]],[1,'edit',0,[[3,4,'D']]]])
ask(2,'batch',[[0,'submit',1],[1,'submit',1]])")
                   (vector first second) (lambda (value) (setq results value))))
            (kill-buffer reader)
            (with-current-buffer second (insert "😀"))
            (with-timeout (5 (ert-fail "No peer proposals"))
              (while (not results) (accept-process-output nil 0.02)))
            (should (vectorp results))
            (should (eq (car (aref results 0)) 'user-error))
            (with-current-buffer (aref results 1)
              (should (equal "😀abcD" (cf-emacs-snapshot-text (cf-emacs-review-snapshot))))
              (with-current-buffer second (insert "x"))
              (should-error (cf-emacs-review-apply)))
            (should (equal "abcd" (with-current-buffer first (buffer-string))))
            (should (equal "😀xabcd" (with-current-buffer second (buffer-string)))))
        (when (and proc (process-live-p proc)) (delete-process proc))
        (dolist (b (list first second other (and (vectorp results) (aref results 1))))
          (when (buffer-live-p b) (kill-buffer b)))))))

(ert-deftest cf-page-recovery-plan ()
  (require 'cf-emacs-recover)
  (should (equal (cf-emacs-recover--plan "abcde" "AbcdE" "ab😀中de")
                 '([[0 1 "A"] [5 6 "E"]] . [nil nil])))
  (should (equal (cf-emacs-recover--plan "abc" "aLbc" "aRbc")
                 '([[1 2 "L"]] . [""])))
  (should (equal (cf-emacs-recover--plan "abc" "aXc" "aXc") '([] . [])))
  (should (equal (cf-emacs-recover--plan "abc" "abc" "") '([] . [])))
  (should (equal (cf-emacs-recover--plan "abc" "ac" "aZc")
                 '([[1 2 ""]] . ["b"])))
  (should (equal (cf-emacs-recover--plan "" "😀" "") '([[0 0 "😀"]] . [nil])))
  (cl-letf (((symbol-function 'internal--region-changes) (lambda (_) t)))
    (should-error (cf-emacs-recover--plan "x" "y" "z") :type 'user-error)))

(ert-deftest cf-page-recovery-review ()
  (cf-page-test "a-b-c-d-e"
    (let (old fresh review save)
      (unwind-protect
          (progn
            (setq reader (cf-emacs-view-large-file path 0 t))
            (with-current-buffer reader
              (should (cf-page-wait))
              (setq old (cf-emacs-remote-edit)))
            (with-current-buffer old
              (erase-buffer)
              (insert "A-b-😀-d-E")
              (should-error (cf-emacs-remote-recover) :type 'user-error))
            (write-region "a-BB-X-d-e" nil path nil 'silent)
            (with-current-buffer reader (cf-page-wait-for-change "a-b-c-d-e"))
            (kill-buffer reader)
            (setq reader (with-current-buffer old (cf-emacs-remote-recover)))
            (with-current-buffer reader
              (should (equal (cf-page-wait) "a-BB-X-d-e"))
              (setq review (cf-emacs-remote-merge)
                    fresh cf-emacs-remote--draft))
            (with-current-buffer review
              (should (string-match-p "Conflict" (buffer-string)))
              (should (equal "A-BB-X-d-E"
                             (cf-emacs-snapshot-text (cf-emacs-review-snapshot))))
              (cf-emacs-review-next)
              (cf-emacs-review-toggle)
              (should (equal "A-BB-😀-d-E"
                             (cf-emacs-snapshot-text (cf-emacs-review-snapshot))))
              (should (= 3 (cf-emacs-review-apply))))
            (with-current-buffer fresh
              (should (equal (buffer-string) "A-BB-😀-d-E"))
              (undo-only 1)
              (should (equal (buffer-string) "a-BB-X-d-e")))
            (with-current-buffer reader
              (should (= cf-emacs-remote--revision 1))
              (setq review (cf-emacs-remote-merge)))
            (with-current-buffer review (should (= 2 (cf-emacs-review-apply))))
            (should (equal (cf-page-disk path) "a-BB-X-d-e"))
            (with-current-buffer fresh (cf-emacs-remote-sync))
            (with-current-buffer reader (should (cf-page-wait)))
            (setq save (with-current-buffer fresh (cf-emacs-remote-review-save)))
            (with-current-buffer save (cf-emacs-remote-approve-save))
            (with-current-buffer reader (cf-page-wait) (should cf-emacs-remote--saved))
            (should (equal "A-BB-X-d-E" (cf-page-disk path)))
            (with-current-buffer old
              (should (buffer-modified-p))
              (should (equal "A-b-😀-d-E" (buffer-string)))))
        (dolist (b (list old fresh review save))
          (when (buffer-live-p b) (kill-buffer b)))))))

(ert-deftest cf-page-recovery-keys ()
  (save-window-excursion
    (cf-page-test "a-b-c"
      (let (old fresh review)
        (unwind-protect
            (progn
              (setq reader (cf-emacs-view-large-file path))
              (switch-to-buffer reader)
              (should (cf-page-wait))
              (execute-kbd-macro (kbd "e"))
              (should (derived-mode-p 'cf-emacs-remote-draft-mode))
              (setq old (current-buffer))
              (erase-buffer)
              (insert "A-b-C")
              (kill-buffer reader)
              (write-region "a-b-X" nil path nil 'silent)
              (execute-kbd-macro (kbd "C-c C-r"))
              (should (derived-mode-p 'cf-emacs-remote-mode))
              (setq reader (current-buffer))
              (should (cf-page-wait))
              (execute-kbd-macro (kbd "m"))
              (should (derived-mode-p 'cf-emacs-review-mode))
              (setq review (current-buffer)
                    fresh (buffer-local-value 'cf-emacs-remote--draft reader))
              (execute-kbd-macro (kbd "n SPC a"))
              (should (equal (with-current-buffer fresh (buffer-string)) "A-b-C"))
              (should (equal (cf-page-disk path) "a-b-X")))
          (dolist (b (list old fresh review))
            (when (buffer-live-p b) (kill-buffer b))))))))

(ert-deftest cf-page-recovery-after-save ()
  ;; Subsequent local typing must be compared to the acknowledged file,
  ;; not the version that preceded the save.
  (cf-page-test "abc"
    (let (old fresh review save)
      (unwind-protect
          (progn
            (setq reader (cf-emacs-view-large-file path 0 t))
            (with-current-buffer reader
              (should (cf-page-wait))
              (setq old (cf-emacs-remote-edit)))
            (with-current-buffer old (insert "X") (cf-emacs-remote-sync))
            (with-current-buffer reader (should (cf-page-wait)))
            (setq save (with-current-buffer old (cf-emacs-remote-review-save)))
            (with-current-buffer save (cf-emacs-remote-approve-save))
            (with-current-buffer old (goto-char (point-max)) (insert "!"))
            (with-current-buffer reader (cf-page-wait) (should cf-emacs-remote--saved))
            (kill-buffer reader)
            (write-region "Yabc" nil path nil 'silent)
            (setq reader (with-current-buffer old (cf-emacs-remote-recover)))
            (with-current-buffer reader
              (should (equal (cf-page-wait) "Yabc"))
              (setq review (cf-emacs-remote-merge) fresh cf-emacs-remote--draft))
            (with-current-buffer review
              (should-not (string-match-p "Conflict" (buffer-string)))
              (should (equal "Yabc!" (cf-emacs-snapshot-text (cf-emacs-review-snapshot)))))
            (with-current-buffer fresh (insert "more"))
            (with-current-buffer review (should-error (cf-emacs-review-apply)))
            (should (equal "Yabc" (cf-page-disk path))))
        (dolist (b (list old fresh review save))
          (when (buffer-live-p b) (kill-buffer b)))))))

(ert-deftest cf-page-recovery-anchor-guards ()
  (require 'cf-emacs-recover)
  (let* ((left (make-string 32 ?a)) (right (make-string 32 ?b))
         (base (concat left "X" right))
         (local (concat left "Y" right)))
    (dolist (disk (list (concat "a" base) (concat base "b")
                        (concat right left) (concat left "X")
                        (concat (upcase left) "X" right) (concat base base)))
      (should-error (cf-emacs-recover--relocated-plan base local disk)
                    :type 'user-error))
    (should-error (cf-emacs-recover--relocated-plan left left left)
                  :type 'user-error)
    (should (equal (cf-emacs-recover--relocated-plan
                    base local (concat "😀中" left "Z" right "tail"))
                   '([[34 35 "Y"]] . ["X"])))))

(ert-deftest cf-page-recovery-shifted ()
  (save-window-excursion
    (dolist (shift '(37 -37))
      (let* ((prefix (make-string 65536 ?p))
             (before (concat (make-string (+ 65536 shift) ?p) "中😀"))
             (left (concat "起" (make-string 31 ?a)))
             (right (concat (make-string 31 ?b) "終"))
             (base (concat left "x-y" right))
             (disk (concat before left "x-新" right "\r\n"))
             (expected (concat before left "😀-新" right "\r\n"))
             (coding-system-for-write 'utf-8-unix)
             old fresh review save)
        (cf-page-test (encode-coding-string (concat prefix base) 'utf-8-unix)
          (unwind-protect
              (progn
                (setq reader (cf-emacs-view-large-file path 2 t))
                (with-current-buffer reader
                  (should (equal base (cf-page-wait)))
                  (setq old (cf-emacs-remote-edit)))
                (kill-buffer reader)
                (switch-to-buffer old)
                (search-forward "x")
                (replace-match "😀")
                (write-region disk nil path nil 'silent)
                (execute-kbd-macro (kbd "C-u C-c C-r"))
                (setq reader (current-buffer))
                (should (equal (cf-page-wait) (substring disk 32768)))
                (execute-kbd-macro (kbd "m"))
                (setq review (current-buffer)
                      fresh (buffer-local-value 'cf-emacs-remote--draft reader))
                (should (= 1 (cf-emacs-review-apply)))
                (should (equal (cf-page-disk path) (encode-coding-string disk 'utf-8-unix)))
                (with-current-buffer fresh
                  (should (equal (buffer-string) (substring expected 32768)))
                  (cf-emacs-remote-sync))
                (with-current-buffer reader (should (cf-page-wait)))
                (setq save (with-current-buffer fresh (cf-emacs-remote-review-save)))
                (with-current-buffer save (cf-emacs-remote-approve-save))
                (with-current-buffer reader (cf-page-wait) (should cf-emacs-remote--saved))
                (should (equal (cf-page-disk path) (encode-coding-string expected 'utf-8-unix)))
                (should (equal (with-current-buffer old (buffer-string))
                               (concat left "😀-y" right))))
            (dolist (b (list old fresh review save))
              (when (buffer-live-p b) (kill-buffer b)))))))))

(ert-deftest cf-page-recovery-clipped ()
  (cf-page-test (concat (make-string 32768 ?x) "tail")
    (let (old)
      (unwind-protect
          (progn
            (setq reader (cf-emacs-view-large-file path 1))
            (with-current-buffer reader
              (should (equal (cf-page-wait) "tail"))
              (setq old (cf-emacs-remote-edit)))
            (with-current-buffer old (insert "local"))
            (kill-buffer reader)
            (write-region (concat "insert" (make-string 32768 ?x) "tail") nil path nil 'silent)
            (setq reader (with-current-buffer old (cf-emacs-remote-recover)))
            (with-current-buffer reader
              (should (cf-page-wait))
              (should-not cf-emacs-remote--target)
              (should-error (cf-emacs-remote-merge) :type 'user-error)
              (should-not cf-emacs-remote--draft))
            (should (equal "localtail" (with-current-buffer old (buffer-string)))))
        (when (buffer-live-p old) (kill-buffer old))))))

(ert-deftest cf-page-cache-overlap ()
  ;; Each internal boundary falls inside a different four-byte scalar.
  (let* ((a (make-string 32765 ?a))
         (b (concat "😀" (make-string 32765 ?b)))
         (c (concat "😀" (make-string 32765 ?c)))
         (d "😀tail")
         (text (concat a b c d)))
    (cf-page-test (encode-coding-string text 'utf-8-unix)
      (setq reader (cf-emacs-view-large-file path))
      (with-current-buffer reader
        (should (equal a (cf-page-wait)))
        (cf-emacs-remote-width 8)
        (should (equal text (cf-page-wait)))
        (should-not cf-emacs-remote--reused)
        (should (= 32765 cf-emacs-remote--skipped))
        (dolist (case (list (list 1 2 (concat b c)) (list 2 1 c)
                            (list 3 8 d) (list 0 4 text)))
          (cf-emacs-remote-goto (car case) (cadr case))
          (should (equal (nth 2 case) (cf-page-wait)))
          (should cf-emacs-remote--reused)
          (should (= 4 (length cf-emacs-remote--cache))))
        ;; Change only the middle.  Never publish mixed versions on a miss.
        (let ((new (concat a (make-string 32769 ?x) c d)))
          (write-region new nil path nil 'silent)
          (cf-page-wait-for-change text)
          (cf-emacs-remote-refresh)
          (should (equal new (cf-page-wait)))
          (should-not cf-emacs-remote--reused)
          (should (= (+ 32769 8) cf-emacs-remote--skipped))
          (cf-emacs-remote-goto 1 1)
          (should (equal (make-string 32766 ?x) (cf-page-wait)))
          (should cf-emacs-remote--reused))))))

(ert-deftest cf-page-shifted-refresh ()
  ;; Match the fixed prefix and displaced suffix, including a clipped end.
  (let* ((text (mapconcat (lambda (c) (make-string 32768 c)) "abcdefgh" ""))
         (at (+ (* 3 32768) 128)))
    (cf-page-test text
      (setq reader (cf-emacs-view-large-file path))
      (with-current-buffer reader
        (should (cf-page-wait))
        (cf-emacs-remote-width 8)
        (should (equal text (cf-page-wait)))
        (dolist (case (list (list (concat (substring text 0 at) "X" (substring text at))
                                  (* 6 32768))
                            (list text (* 7 32768))
                            (list (substring text 1) (* 7 32768))
                            ;; Reinserting the first byte reuses even the short EOF page.
                            (list text (1- (* 8 32768)))
                            (list (concat "中" text) (* 7 32768))))
          (let ((new (car case)) (old (buffer-string)))
            (write-region new nil path nil 'silent)
            (cf-page-wait-for-change old)
            (cf-emacs-remote-refresh)
            (should (equal (decode-coding-string
                            (substring (encode-coding-string new 'utf-8-unix)
                                       0 (min (string-bytes new) (* 8 32768)))
                            'utf-8-unix)
                           (cf-page-wait)))
            (should (= (cadr case) cf-emacs-remote--skipped))))))))

(ert-deftest cf-page-shifted-utf8 ()
  ;; The old page starts one byte before its nominal position, inside
  ;; the four-byte scalar's extent.  After insertion the view starts at
  ;; the nominal position and the cached bytes start three bytes later.
  (let* ((prefix (make-string 32767 ?p))
         (tail (concat "😀" (make-string 32765 ?a) "tail"))
         (text (concat prefix tail)))
    (cf-page-test (encode-coding-string text 'utf-8-unix)
      (setq reader (cf-emacs-view-large-file path 1))
      (with-current-buffer reader
        (should (cf-page-wait))
        (cf-emacs-remote-width 2)
        (should (equal tail (cf-page-wait)))
        (should (= 32767 cf-emacs-remote--start))
        (write-region (concat "1234" text) nil path nil 'silent)
        (cf-page-wait-for-change tail)
        (cf-emacs-remote-refresh)
        (should (equal (concat "ppp" tail) (cf-page-wait)))
        (should (= 32768 cf-emacs-remote--start))
        (should (= (string-bytes tail) cf-emacs-remote--skipped))))))

(ert-deftest cf-page-shifted-frames ()
  (with-temp-buffer
    (let* ((a (make-string 32768 ?a))
           (text (concat "x" a "y"))
           (header (format "MOVE 0 32770 0 32770 %s " (internal--page-digest text))))
      (setq cf-emacs-remote--cache (list (cons 0 a) (cons 1 "z"))
            cf-emacs-remote--pending 0 cf-emacs-remote--width 2
            cf-emacs-remote--features '(delta shift)
            cf-emacs-remote--delta-request 'delta)
      (should-error (cf-emacs-remote--receive (concat header "1 -1\nxy")))
      (setq cf-emacs-remote--delta-request 'shift)
      (dolist (body '("1\nxy" "-1 -1\n" "-2 0\n" "1 2\n" "3 -1\n"
                      "1 -1\nxx" "1 -1\nxyz"))
        (setq cf-emacs-remote--input "" cf-emacs-remote--incoming nil)
        (should-error (cf-emacs-remote--receive (concat header body)))
        (should (zerop (buffer-size)))
        (should (zerop cf-emacs-remote--revision)))
      (setq cf-emacs-remote--input "" cf-emacs-remote--incoming nil)
      (mapc (lambda (c) (cf-emacs-remote--receive (unibyte-string c)))
            (concat header "1 -1\nxy"))
      (should (equal text (buffer-string)))
      (should (= cf-emacs-remote--revision 1)))))

(ert-deftest cf-page-delta-resize ()
  (let* ((first (make-string 32768 ?a))
         (middle (make-string 32768 ?b))
         (text (concat first middle "end")))
    (cf-page-test text
      (setq reader (cf-emacs-view-large-file path))
      (with-current-buffer reader
        (should (equal first (cf-page-wait)))
        (cf-emacs-remote-width 3)
        (should (equal text (cf-page-wait)))
        (write-region first nil path nil 'silent)
        (cf-page-wait-for-change text)
        (cf-emacs-remote-refresh)
        (should (equal first (cf-page-wait)))
        (should cf-emacs-remote--reused)
        (should (= cf-emacs-remote--skipped 32768))
        (let ((new (concat first (make-string 32768 ?x) "end")))
          (write-region new nil path nil 'silent)
          (cf-page-wait-for-change first)
          (cf-emacs-remote-refresh)
          (should (equal new (cf-page-wait)))
          (should (= 32771 cf-emacs-remote--skipped))
          (should (string-search "Reused 32771" (cf-emacs-remote--header))))))))

(ert-deftest cf-page-delta-negotiation ()
  (with-temp-buffer
    (setq cf-emacs-remote--cache (list (cons 0 "abc"))
          cf-emacs-remote--cache-size 32772)
    (should (equal "W 2 0\n" (cf-emacs-remote--request 0 2)))
    (setq cf-emacs-remote--delta-supported t
          cf-emacs-remote--protocol 'opening cf-emacs-remote--pending 0)
    (should (equal (concat "D 2 0\n" (internal--page-digest "abc") (make-string 64 ?-))
                   (cf-emacs-remote--request 0 2)))
    ;; If the host was downgraded, do not accept a partial response.
    (should-error (cf-emacs-remote--receive "CAPS 2 batch\n"))
    (cf-emacs-remote--stop)
    (should (equal "W 2 0\n" (cf-emacs-remote--request 0 2)))))

(ert-deftest cf-page-delta-frames ()
  (with-temp-buffer
    (let* ((a (make-string 32768 ?a))
           (text (concat a "xy"))
           (header (format "PART 0 32770 0 32770 %s " (internal--page-digest text))))
      (setq cf-emacs-remote--cache (list (cons 0 a))
            cf-emacs-remote--pending 0 cf-emacs-remote--width 2
            cf-emacs-remote--features '(delta))
      (should-error (cf-emacs-remote--receive (concat header "-32768 2\nxy")))
      (setq cf-emacs-remote--delta-request t)
      (dolist (body '("-32768 2\nxx" "-32768 2\nxyz" "-32768 -2\n"
                      "-32768 0\n" "-32767 3\nxyz" "-32768 1 1\nxy" "32768 2\n"))
        (setq cf-emacs-remote--input "" cf-emacs-remote--incoming nil)
        (should-error (cf-emacs-remote--receive (concat header body)))
        (should (zerop (buffer-size)))
        (should (zerop cf-emacs-remote--revision)))
      (setq cf-emacs-remote--input "" cf-emacs-remote--incoming nil)
      (mapc (lambda (c) (cf-emacs-remote--receive (unibyte-string c)))
            (concat header "-32768 2\nxy"))
      (should (equal text (buffer-string)))
      (should (= cf-emacs-remote--revision 1)))))

(ert-deftest cf-page-cache-limit ()
  (cf-page-test (make-string (* 9 32768) ?x)
    (setq reader (cf-emacs-view-large-file path))
    (with-current-buffer reader
      (dotimes (i 9)
        (unless (zerop i) (cf-emacs-remote-next))
        (should (= (length (cf-page-wait)) 32768))
        (should-not cf-emacs-remote--reused))
      (should (= (length cf-emacs-remote--cache) 8))
      (should-not (cf-emacs-remote--cached 0 1))
      (should-not (cf-emacs-remote--cached 0 8))
      (cf-emacs-remote-goto 1 8)
      (should (= (length (cf-page-wait)) (* 8 32768)))
      (should cf-emacs-remote--reused)
      (cf-emacs-remote-goto 0 1)
      (should (cf-page-wait))
      (should-not cf-emacs-remote--reused))))

(ert-deftest cf-page-digest ()
  (should (equal (internal--page-digest "abc")
                 "6437b3ac38465133ffb63b75273a8db548c558465d79db03fd359c6cd5bd9d85"))
  (should-error (internal--page-digest "😀"))
  (should-error (internal--page-digest (make-string 294913 ?x))))

(ert-deftest cf-page-sparse ()
  (cf-page-test ""
    (let ((coding-system-for-write 'no-conversion)
          (offset (* 512 1024 1024)))
      (write-region "tail" nil path offset 'silent)
      (should (= (+ offset 4) (file-attribute-size (file-attributes path))))
      (let ((before (nth 4 (memory-use-counts))))
        (setq reader (cf-emacs-view-large-file path 16384))
        (with-current-buffer reader
          (should (equal (cf-page-wait) "tail"))
          (should (= cf-emacs-remote--start offset))
          (should (< (- (nth 4 (memory-use-counts)) before) 1000000)))))))

(ert-deftest cf-page-intervening-edit ()
  (cf-page-test "abc"
    (setq reader (cf-emacs-view-large-file path))
    (with-current-buffer reader
      (should (equal (cf-page-wait) "abc"))
      (cf-emacs-remote-goto 0)
      (let ((inhibit-read-only t)) (insert "local"))
      (should-not (cf-page-wait))
      (should (equal (buffer-string) "localabc"))
      (should (buffer-modified-p)))))

(ert-deftest cf-page-idle-watch ()
  (dolist (operation '(overwrite append delete partial))
    (cf-page-test "abc"
      (setq reader (cf-emacs-view-large-file path))
      (with-current-buffer reader
        (should (equal (cf-page-wait) "abc"))
        (pcase operation
          ('overwrite (write-region "xyz" nil path nil 'silent))
          ('append (write-region "xyz" nil path t 'silent))
          ('delete (delete-file path))
          ('partial
           ;; Even a fragmented next request must not block invalidation.
           (internal--process-send-frame cf-emacs-remote--process "P ")
           (accept-process-output nil 0.05)
           (should (process-live-p cf-emacs-remote--process))
           (write-region "x" nil path nil 'silent)))
        (cf-page-wait-for-change "abc")
        (should-error (cf-emacs-remote-goto 0) :type 'user-error)))))

(ert-deftest cf-page-retarget ()
  ;; Only the path changes.  A watch on the old target gets no event.
  (let* ((dir (make-temp-file "page-link" t))
         (link (expand-file-name "link" dir))
         (other (expand-file-name "other" dir)))
    (unwind-protect
        (cf-page-test "abc"
          (write-region "xyz" nil other nil 'silent)
          (make-symbolic-link path link)
          (setq reader (cf-emacs-view-large-file link))
          (with-current-buffer reader
            (should (equal (cf-page-wait) "abc"))
            (make-symbolic-link other link t)
            (cf-page-wait-for-change "abc")
            (cf-emacs-remote-refresh)
            (should (equal (cf-page-wait) "xyz"))
            (should-not cf-emacs-remote--reused)))
      (delete-directory dir t))))

(ert-deftest cf-page-empty-and-invalid ()
  (cf-page-test ""
    (setq reader (cf-emacs-view-large-file path))
    (with-current-buffer reader
      (should (equal "" (cf-page-wait)))
      (cf-emacs-remote-refresh)
      (should (equal "" (cf-page-wait)))
      (should cf-emacs-remote--reused)
      (should-error (cf-emacs-remote-next))))
  (cf-page-test (unibyte-string 255)
    (setq reader (cf-emacs-view-large-file path))
    (with-current-buffer reader
      (should-not (cf-page-wait))
      (should (string-match-p "UTF-8" cf-emacs-remote--failure))))
  (cf-page-test "cancel"
    (setq reader (cf-emacs-view-large-file path))
    (let ((proc (buffer-local-value 'cf-emacs-remote--process reader)))
      (kill-buffer reader)
      (should-not (process-live-p proc)))))

(defun cf-page-test-ssh-peer (host)
  "Exercise both peer protocols with an SSH reader on HOST."
  (cf-page-test "abc"
    (let (draft local local-reader proc one many save)
      (unwind-protect
          (progn
            (setq reader (cf-emacs-remote-view host path 0 t)
                  local-reader (cf-emacs-view-large-file path))
            (with-current-buffer local-reader
              (should (cf-page-wait))
              (setq local (cf-emacs-remote-edit)))
            (with-current-buffer reader
              (should (equal "abc" (cf-page-wait)))
              (cf-emacs-remote-refresh)
              (should (equal "abc" (cf-page-wait)))
              (should cf-emacs-remote--reused)
              (cf-emacs-remote-find "bc")
              (should (equal "abc" (cf-page-wait)))
              (should (= (point) 2))
              (setq draft (cf-emacs-remote-edit)))
            (with-current-buffer draft
              (insert "e\u0301😀  \n")
              (goto-char (point-min))
              (cl-letf (((symbol-function 'make-process)
                         (lambda (&rest _) (ert-fail "Unexpected launch")))
                        ((symbol-function 'yes-or-no-p) (lambda (_) nil)))
                (should-error (call-interactively #'cf-emacs-ssh-peer) :type 'user-error)
                (should-error (cf-emacs-ssh-peer "elsewhere") :type 'user-error)
                (should-error (cf-emacs-ssh-peer host (vector draft local)) :type 'user-error))
              (setq proc (cf-emacs-ssh-peer host nil (lambda (value) (setq one value))))
              (with-timeout (6 (ert-fail "SSH v1 timeout"))
                (while (not one) (accept-process-output nil 0.02)))
              (should (buffer-live-p one))
              (setq proc (cf-emacs-ssh-peer host (vector draft draft)
                                            (lambda (value) (setq many value))))
              (goto-char (point-max))
              (insert "!")
              (with-timeout (6 (ert-fail "SSH v2 timeout"))
                (while (not many) (accept-process-output nil 0.02)))
              (should (vectorp many))
              (should (equal (buffer-string) "e\u0301😀  \nabc!")))
            (with-current-buffer one (should-error (cf-emacs-review-apply)))
            (should (equal (cl-map 'list
                                   (lambda (review)
                                     (with-current-buffer review
                                       (cf-emacs-snapshot-text (cf-emacs-review-snapshot))))
                                   many)
                           '("e\u0301😀\nabc!" "é😀\nabc!")))
            (with-current-buffer (aref many 1) (cf-emacs-review-apply))
            (should (equal "abc" (cf-page-disk path)))
            (with-current-buffer draft (cf-emacs-remote-sync))
            (with-current-buffer reader (should (cf-page-wait)))
            (setq save (with-current-buffer draft (cf-emacs-remote-review-save)))
            (with-current-buffer save (cf-emacs-remote-approve-save))
            (with-current-buffer reader (cf-page-wait) (should cf-emacs-remote--saved))
            (should (equal (encode-coding-string "é😀\nabc!" 'utf-8-unix)
                           (cf-page-disk path)))
            (with-current-buffer local-reader (cf-page-wait-for-change "abc")))
        (when (and proc (process-live-p proc)) (delete-process proc))
        (dolist (b (append (list draft local local-reader one save) (and (vectorp many) many) nil))
          (when (buffer-live-p b) (kill-buffer b)))))))

(ert-deftest cf-page-ssh-peer ()
  (skip-unless (executable-find "python3"))
  (let* ((dir (make-temp-file "page-peer-" t))
         (program (expand-file-name "ssh" dir))
         (process-environment (copy-sequence process-environment))
         (exec-path (list dir)))
    (unwind-protect
        (progn
          (setenv "CF_READER" (expand-file-name "emacs-remote" exec-directory))
          (setenv "CF_PEER" (expand-file-name "../../tools/peer/clean_line.py"
                                               (file-name-directory
                                                (symbol-file 'cf-page-test-ssh-peer))))
          (with-temp-file program
            (insert "#!/bin/sh\n"
                    "test \"$#\" = 10 || exit 42\n"
                    "test \"$8\" = example || exit 43\n"
                    "shift 8\n"
                    "case \"$*\" in\n"
                    "'emacs-remote --edit') exec \"$CF_READER\" --edit;;\n"
                    "'emacs-peer --v1'|'emacs-peer --v2') exec python3 -I \"$CF_PEER\" \"$2\";;\n"
                    "*) exit 44;; esac\n"))
          (set-file-modes program #o700)
          (cf-page-test-ssh-peer "example"))
      (delete-directory dir t))))

(defun cf-page-test-ssh-recovery (host path &optional duplicate)
  "Replace the disposable fixture at HOST and PATH from two SSH sessions.
With DUPLICATE, create an ambiguous boundary and expect recovery to stop."
  (let* ((prefix (make-string 32768 ?p))
         (left (make-string 32 ?a))
         (right (make-string 32 ?b))
         (base (concat left "x-y-z" right))
         (local (concat left "😀-L-z" right))
         (shift (if duplicate (concat left "中") "中"))
         (disk (concat shift prefix left "x-R-Z" right))
         (merged (concat shift prefix left "😀-R-Z" right))
         reader writer old other stale save recovery review fresh verify)
    (unwind-protect
        (progn
          (setq reader (cf-emacs-remote-view host path 1 t)
                writer (cf-emacs-remote-view host path 0 t))
          (with-current-buffer reader
            (should (equal base (cf-page-wait)))
            (setq old (cf-emacs-remote-edit)))
          (with-current-buffer old
            (erase-buffer)
            (insert local)
            (cf-emacs-remote-sync))
          (with-current-buffer reader (should (cf-page-wait)))
          (setq stale (with-current-buffer old (cf-emacs-remote-review-save)))
          (with-current-buffer writer
            (should (equal prefix (cf-page-wait)))
            (when duplicate
              (cf-emacs-remote-next)
              (should (equal base (cf-page-wait))))
            ;; Exercise both a full cache hit and a delta as editable bases.
            (cf-emacs-remote-goto 0 2)
            (should (equal (concat prefix base) (cf-page-wait)))
            (if duplicate (should cf-emacs-remote--reused)
              (should (= 32768 cf-emacs-remote--skipped)))
            (setq other (cf-emacs-remote-edit)))
          (with-current-buffer other
            (erase-buffer)
            (insert disk)
            (cf-emacs-remote-sync))
          (with-current-buffer writer (should (cf-page-wait)))
          (setq save (with-current-buffer other (cf-emacs-remote-review-save)))
          (with-current-buffer save (cf-emacs-remote-approve-save))
          (with-current-buffer writer
            (cf-page-wait)
            (should cf-emacs-remote--saved)
            ;; The first page now starts after the inserted UTF-8 prefix.
            (cf-emacs-remote-refresh)
            (should (equal disk (cf-page-wait)))
            (should (= 32768 cf-emacs-remote--skipped)))
          (with-current-buffer reader (cf-page-wait-for-change base))
          (with-current-buffer stale
            (should-error (cf-emacs-remote-approve-save) :type 'user-error))
          (setq recovery (with-current-buffer old (cf-emacs-remote-recover t)))
          (with-current-buffer recovery
            (should (equal disk (cf-page-wait)))
            (should (equal host cf-emacs-remote--host))
            (if duplicate
                (progn
                  (should-error (cf-emacs-remote-merge) :type 'user-error)
                  (should-not cf-emacs-remote--draft))
              (setq review (cf-emacs-remote-merge) fresh cf-emacs-remote--draft)
              (with-current-buffer review
                (should (string-match-p "Conflict" (buffer-string)))
                (should (equal merged (cf-emacs-snapshot-text (cf-emacs-review-snapshot))))
                (should (= 1 (cf-emacs-review-apply))))
              (with-current-buffer fresh (cf-emacs-remote-sync))
              (should (cf-page-wait))
              (setq save (with-current-buffer fresh (cf-emacs-remote-review-save)))
              (with-current-buffer save (cf-emacs-remote-approve-save))
              (cf-page-wait)
              (should cf-emacs-remote--saved)))
          (setq verify (cf-emacs-remote-view host path))
          (with-current-buffer verify
            (should (cf-page-wait))
            (cf-emacs-remote-width 2)
            (should (equal (if duplicate disk merged) (cf-page-wait))))
          (with-current-buffer old
            (should (buffer-modified-p))
            (should (equal local (buffer-string)))))
      (dolist (buf (list reader writer old other stale save recovery review fresh verify))
        (when (buffer-live-p buf) (kill-buffer buf))))))

(ert-deftest cf-page-ssh-recovery ()
  (let* ((dir (make-temp-file "page-recovery-" t))
         (exec-path (list dir))
         (program (expand-file-name "ssh" dir))
         (process-environment (copy-sequence process-environment)))
    (unwind-protect
        (progn
          (setenv "CF_READER" (expand-file-name "emacs-remote" exec-directory))
          (with-temp-file program
            (insert "#!/bin/sh\nshift 8\nexec \"$CF_READER\" \"$2\"\n"))
          (set-file-modes program #o700)
          (let ((cf-emacs-remote-serial-hosts '("example")))
            (dolist (duplicate '(nil t))
              (cf-page-test (concat (make-string 32768 ?p) (make-string 32 ?a)
                                    "x-y-z" (make-string 32 ?b))
                (cf-page-test-ssh-recovery "example" path duplicate)))))
      (delete-directory dir t))))

(ert-deftest cf-page-ssh-queue ()
  ;; Use local processes with explicit host identities.  No SSH server needed.
  (cf-page-test "abc"
    (let* ((cf-emacs-remote-serial-hosts '("alpha" "beta"))
           (cf-emacs-remote--queues (make-hash-table :test #'equal))
           (command (list (expand-file-name "emacs-remote" exec-directory) "--stdio"))
           (open (lambda (host &optional file)
                   (cf-emacs-remote--open command (or file path) 0 host nil host)))
           first queued cancelled other missing last)
      (unwind-protect
          (progn
            (setq first (funcall open "alpha")
                  queued (funcall open "alpha")
                  cancelled (funcall open "alpha")
                  other (funcall open "beta")
                  missing (funcall open "alpha" (concat path "-missing"))
                  last (funcall open "alpha"))
            (should (buffer-local-value 'cf-emacs-remote--process first))
            (should (buffer-local-value 'cf-emacs-remote--process other))
            (dolist (b (list queued cancelled missing last))
              (with-current-buffer b
                (should-not cf-emacs-remote--process)
                (should (string-match-p "Waiting" (cf-emacs-remote--header)))
                (should-error (cf-emacs-remote-refresh) :type 'user-error)))
            (kill-buffer cancelled)
            (kill-buffer first)
            (with-current-buffer queued (should (equal "abc" (cf-page-wait))))
            (with-current-buffer missing
              (should-not (cf-page-wait))
              (should (string-match-p "Cannot open" cf-emacs-remote--failure)))
            (with-current-buffer last (should (equal "abc" (cf-page-wait))))
            (with-current-buffer other (should (equal "abc" (cf-page-wait))))
            (should (zerop (hash-table-count cf-emacs-remote--queues)))
            ;; Reopening one connected reader does not block another's reads.
            (with-current-buffer queued (cf-emacs-remote-refresh))
            (with-current-buffer last
              (cf-emacs-remote-goto 0)
              (should (equal "abc" (cf-page-wait))))
            (with-current-buffer queued (should (equal "abc" (cf-page-wait))))
            (should (zerop (hash-table-count cf-emacs-remote--queues))))
        (dolist (b (list first queued cancelled other missing last))
          (when (buffer-live-p b) (kill-buffer b)))))))

(ert-deftest cf-page-ssh-arguments ()
  ;; Only this stand-in is on exec-path.  No SSH connection is made.
  (let* ((dir (make-temp-file "page-ssh-" t))
         (exec-path (list dir))
         (program (expand-file-name "ssh" dir))
         (process-environment (copy-sequence process-environment)))
    (unwind-protect
        (progn
          (setenv "CF_READER" (expand-file-name "emacs-remote" exec-directory))
          (with-temp-file program
            (insert "#!/bin/sh\n"
                    "test \"$#\" = 10 || exit 42\n"
                    "test \"$*\" = '-T -a -x -oBatchMode=yes -oClearAllForwardings=yes -oStrictHostKeyChecking=yes -- example emacs-remote --stdio' || exit 43\n"
                    "exec \"$CF_READER\" --stdio\n"))
          (set-file-modes program #o700)
          (should (equal (executable-find "ssh") program))
          (should-error (cf-emacs-remote-view "-opt" "/a") :type 'user-error)
          (should-error (cf-emacs-remote-view "bad host" "/a") :type 'user-error)
          (should-error (cf-emacs-remote-view "example" "relative") :type 'user-error)
          (cf-page-test "ok"
            (setq reader (cf-emacs-remote-view "example" path))
            (with-current-buffer reader
              (should (equal (cf-page-wait) "ok"))
              (cf-emacs-remote-refresh)
              (should (equal (cf-page-wait) "ok"))
              (should cf-emacs-remote--reused)
              (let ((draft (cf-emacs-remote-edit)))
                (unwind-protect
                    (progn
                      (with-current-buffer draft (insert "中") (cf-emacs-remote-sync))
                      (should (equal (cf-page-wait) "ok"))
                      (should (equal cf-emacs-remote--head "中ok")))
                  (kill-buffer draft)))
              (write-region "edited" nil path nil 'silent)
              (cf-page-wait-for-change "ok")))
          ;; The only difference in the save-capable command is the
          ;; constant mode argument.  The path still travels on stdin.
          (with-temp-file program
            (insert "#!/bin/sh\n"
                    "test \"$*\" = '-T -a -x -oBatchMode=yes -oClearAllForwardings=yes -oStrictHostKeyChecking=yes -- example emacs-remote --edit' || exit 43\n"
                    "exec \"$CF_READER\" --edit\n"))
          (set-file-modes program #o700)
          (cf-page-test "abc"
            (setq reader (cf-emacs-remote-view "example" path 0 t))
            (with-current-buffer reader
              (should (equal (cf-page-wait) "abc"))
              (let ((draft (cf-emacs-remote-edit)) review)
                (unwind-protect
                    (progn
                      (with-current-buffer draft (insert "x") (cf-emacs-remote-sync))
                      (should (cf-page-wait))
                      (setq review (with-current-buffer draft (cf-emacs-remote-review-save)))
                      (with-current-buffer review
                        (should (search-forward (concat "example:" path) nil t))
                        (cf-emacs-remote-approve-save))
                      (cf-page-wait)
                      (should cf-emacs-remote--saved)
                      (should (equal (cf-page-disk path) "xabc")))
                  (when (buffer-live-p review) (kill-buffer review))
                  (kill-buffer draft))))))
      (delete-directory dir t))))

(ert-deftest cf-page-range-fragments ()
  (let* ((text (concat (make-string 32767 ?x) "😀中\0tail"))
         (body (encode-coding-string text 'utf-8-unix))
         (header (format "ER1 0 %d 0 %d\n" (length body) (length body))))
    (with-temp-buffer
      (setq cf-emacs-remote--pending 0 cf-emacs-remote--width 2)
      (dotimes (i (length header))
        (cf-emacs-remote--receive (substring header i (1+ i))))
      (let ((pos 0))
        (while (< pos (length body))
          (let ((end (min (+ pos 31) (length body))))
            (cf-emacs-remote--receive (substring body pos end))
            (setq pos end))))
      (should (equal (buffer-string) text))
      (should-not cf-emacs-remote--incoming))
    (with-temp-buffer
      (setq cf-emacs-remote--pending 0 cf-emacs-remote--width 2)
      (cf-emacs-remote--receive header)
      (cf-emacs-remote--receive (substring body 0 -1))
      (should-error (cf-emacs-remote--receive "xx"))
      (should (zerop (buffer-size)))
      (cf-emacs-remote--stop)
      (should-not cf-emacs-remote--incoming))))

(ert-deftest cf-page-bad-reply ()
  (with-temp-buffer
    (setq cf-emacs-remote--pending 0)
    (dolist (bad '("SAME 0 0 0 0\n" "SAME 0 3 0 3\nabc" "bad\n" "ER1 0 3 0 3\nmore" "ER1 0 99999 0 1\na"
                   "ER1 1 1 0 1\na" "ER1 0 5 0 4\n1234"))
      (setq cf-emacs-remote--input "")
      (should-error (cf-emacs-remote--receive bad))
      (should (zerop (buffer-size))))
    (setq cf-emacs-remote--input "")
    (cf-emacs-remote--receive "ER1 0 4 0 4\n")
    (let ((bytes (encode-coding-string "😀" 'utf-8-unix)))
      (cf-emacs-remote--receive (substring bytes 0 1))
      (should (zerop (buffer-size)))
      (cf-emacs-remote--receive (substring bytes 1))
      (should (equal (buffer-string) "😀")))))

;;; remote-tests.el ends here
