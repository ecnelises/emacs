;;; cf-emacs-remote.el --- UTF-8 pages and private drafts over a helper pipe -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Keep one open file per helper.  Local and SSH sessions use identical
;; binary framing.  Never interpolate the file name into a shell command.

;;; Code:

(require 'cf-emacs-refactoring)
(declare-function internal--process-send-frame "process.c" (process frame))

(declare-function internal--process-send-page-edit "process.c" (process frame))
(declare-function internal--region-changes "editfns.c" (source))
(declare-function internal--page-digest "editfns.c" (data))

(autoload 'cf-emacs-remote-recover "cf-emacs-recover" nil t)
(autoload 'cf-emacs-remote-merge "cf-emacs-recover" nil t)

;; The draft must retain its original bytes even if its reader navigates,
;; evicts the page, refreshes the file or is killed entirely.
(cl-defstruct (cf-emacs-remote--origin (:copier nil))
  command opening target page width start size bytes host)
(defcustom cf-emacs-remote-serial-hosts nil
  "SSH aliases for which page readers should start one at a time.
Match the exact alias, including any user prefix.  Wait only until
the previous opening succeeds, fails or is cancelled.  Already open
readers operate independently.  The default allows parallel opens."
  :type '(repeat string)
  :group 'files)

(defvar cf-emacs-remote--queues (make-hash-table :test #'equal))
(defvar-local cf-emacs-remote--ticket nil)
(defvar-local cf-emacs-remote--host nil)
(defvar-local cf-emacs-remote--origin nil)
(defvar-local cf-emacs-remote--recover-from nil)
(defvar-local cf-emacs-remote--command nil)
(defvar-local cf-emacs-remote--target nil)
(defvar-local cf-emacs-remote--saved nil)
(defvar-local cf-emacs-remote--outcome nil)
(defvar-local cf-emacs-remote--approval nil)
(defvar-local cf-emacs-remote--opening nil)
(defvar-local cf-emacs-remote--cache nil)
(defvar-local cf-emacs-remote--cache-size nil
  "Last published file size, retained across opens to clip cache lookups.")
(defvar-local cf-emacs-remote--reused nil)
(defvar-local cf-emacs-remote--delta-supported nil)
(defvar-local cf-emacs-remote--delta-request nil)
(defvar-local cf-emacs-remote--skipped 0)
(defconst cf-emacs-remote--block 32768)
(defconst cf-emacs-remote--max-width 8)
(defconst cf-emacs-remote--draft-limit
  (* (1+ cf-emacs-remote--max-width) cf-emacs-remote--block))
(defvar-local cf-emacs-remote--width 1)
(defvar-local cf-emacs-remote--process nil)
(defvar-local cf-emacs-remote--protocol nil)
(defvar-local cf-emacs-remote--features nil)

(defun cf-emacs-remote-capabilities ()
  "Return the live helper features of this page viewer as symbols.
A legacy connection offers only `page'.  Before the first response
and after disconnection return nil."
  (copy-sequence cf-emacs-remote--features))

(defun cf-emacs-remote--require (feature)
  (unless (memq feature cf-emacs-remote--features)
    (user-error "Helper lacks %s support. Upgrade emacs-remote and refresh" feature)))

(defvar-local cf-emacs-remote--stderr nil)
(defvar-local cf-emacs-remote--page nil)
(defvar-local cf-emacs-remote--size nil)
(defvar-local cf-emacs-remote--start nil)
(defvar-local cf-emacs-remote--pending nil)
(defvar-local cf-emacs-remote--query nil)
(defvar-local cf-emacs-remote--from nil)
(defvar-local cf-emacs-remote--backward nil)
(defvar-local cf-emacs-remote--hit nil)
(defvar-local cf-emacs-remote--highlight nil)

(defun cf-emacs-remote--clear-search ()
  (when cf-emacs-remote--highlight (delete-overlay cf-emacs-remote--highlight))
  (setq cf-emacs-remote--highlight nil cf-emacs-remote--query nil
        cf-emacs-remote--hit nil cf-emacs-remote--from nil
        cf-emacs-remote--backward nil))

(defvar-local cf-emacs-remote--input "")
(defvar-local cf-emacs-remote--incoming nil)
(cl-defstruct (cf-emacs-remote--body (:copier nil))
  page size start remaining chunks digest parts)
(defvar-local cf-emacs-remote--failure nil)
;; The version counts accepted page reads and draft edits on this pipe.
(defvar-local cf-emacs-remote--revision 0)
(defvar-local cf-emacs-remote--head nil)
(defvar-local cf-emacs-remote--draft nil)
(defvar-local cf-emacs-remote--sent nil)
(defvar-local cf-emacs-remote--reader nil)

(defun cf-emacs-remote--resume-opening (ticket)
  "Start TICKET if it still heads its host queue."
  (when (buffer-live-p (car ticket))
    (with-current-buffer (car ticket)
      (when (and (eq ticket cf-emacs-remote--ticket)
                 (eq ticket (car (gethash cf-emacs-remote--host cf-emacs-remote--queues))))
        (condition-case err
            (cf-emacs-remote--launch cf-emacs-remote--pending nil)
          (error
           (when cf-emacs-remote--ticket
             (cf-emacs-remote--fail (error-message-string err)))))))))

(defun cf-emacs-remote--release-opening ()
  "Drop this reader's ticket.  Defer starting the next process outside filters."
  (when cf-emacs-remote--ticket
    (let* ((queue (gethash cf-emacs-remote--host cf-emacs-remote--queues))
           (active (eq cf-emacs-remote--ticket (car queue)))
           (rest (delq cf-emacs-remote--ticket queue)))
      (setq cf-emacs-remote--ticket nil)
      (if rest
          (progn
            (puthash cf-emacs-remote--host rest cf-emacs-remote--queues)
            (when active (run-at-time 0 nil #'cf-emacs-remote--resume-opening (car rest))))
        (remhash cf-emacs-remote--host cf-emacs-remote--queues)))))

(defun cf-emacs-remote--stop (&optional retry)
  "Release the file session and stderr pipe.  Keep the slot for a RETRY."
  (when (and (eq cf-emacs-remote--pending 'save)
             (buffer-live-p cf-emacs-remote--draft))
    (with-current-buffer cf-emacs-remote--draft
      (setq cf-emacs-remote--outcome "Save unconfirmed. Reopen and verify before retrying")))
  (dolist (proc (list cf-emacs-remote--process cf-emacs-remote--stderr))
    (when proc
      (set-process-sentinel proc #'ignore)
      (set-process-filter proc #'ignore)
      (delete-process proc)))
  (unless retry (cf-emacs-remote--release-opening))
  (cf-emacs-remote--clear-search)
  (setq cf-emacs-remote--delta-request nil
        cf-emacs-remote--protocol nil cf-emacs-remote--features nil
        cf-emacs-remote--process nil cf-emacs-remote--stderr nil
        cf-emacs-remote--pending nil cf-emacs-remote--input ""
        cf-emacs-remote--incoming nil cf-emacs-remote--recover-from nil
        cf-emacs-remote--revision 0 cf-emacs-remote--head nil
        cf-emacs-remote--sent nil cf-emacs-remote--draft nil)
  (force-mode-line-update t))

(defun cf-emacs-remote--fail (reason)
  (cf-emacs-remote--stop)
  (setq cf-emacs-remote--failure reason)
  (force-mode-line-update)
  (message "Page reader: %s" reason))

(defun cf-emacs-remote--last ()
  (/ (max 0 (1- cf-emacs-remote--size)) cf-emacs-remote--block))

(defun cf-emacs-remote--page-label ()
  (let ((last (min (cf-emacs-remote--last)
                   (+ cf-emacs-remote--page cf-emacs-remote--width -1))))
    (if (= last cf-emacs-remote--page)
        (format "Page %d" last)
      (format "Pages %d-%d" cf-emacs-remote--page last))))

(defun cf-emacs-remote--header ()
  (concat
   (cond (cf-emacs-remote--failure (format " Stopped: %s" cf-emacs-remote--failure))
         (cf-emacs-remote--saved " Saved   Previous view   r Reload")
         ((eq cf-emacs-remote--pending 'save) " Saving reviewed range")
         ((eq cf-emacs-remote--pending 'edit) " Syncing draft")
         ((eq cf-emacs-remote--pending 'find) " Searching file   C-c C-k Stop")
         ((and cf-emacs-remote--ticket (not cf-emacs-remote--process))
          " Waiting for earlier SSH reader   q Cancel")
         (cf-emacs-remote--pending (format " Loading page %d" cf-emacs-remote--pending))
         (cf-emacs-remote--page
          (format " %s/%d   Byte %d of %d%s"
                  (cf-emacs-remote--page-label) (cf-emacs-remote--last)
                  cf-emacs-remote--start cf-emacs-remote--size
                  (cond (cf-emacs-remote--reused "   Revalidated")
                        ((> cf-emacs-remote--skipped 0)
                         (format "   Reused %d bytes" cf-emacs-remote--skipped))
                        (t "")))))
   (if (eq cf-emacs-remote--protocol 1) "   Legacy helper: local drafts only" "")
   (if cf-emacs-remote--recover-from "   m Review recovery" "")
   "   n/p Next/previous   g Jump   / ? Find   . , Repeat   w Width   e Draft   r Refresh   q Close"))

(defvar-keymap cf-emacs-remote-mode-map
  :parent special-mode-map
  "n" #'cf-emacs-remote-next
  "p" #'cf-emacs-remote-previous
  "g" #'cf-emacs-remote-goto
  "/" #'cf-emacs-remote-find
  "?" #'cf-emacs-remote-find-backward
  "." #'cf-emacs-remote-find-next
  "," #'cf-emacs-remote-find-previous
  "C-c C-k" #'cf-emacs-remote-cancel-find
  "w" #'cf-emacs-remote-width
  "m" #'cf-emacs-remote-merge
  "e" #'cf-emacs-remote-edit
  "r" #'cf-emacs-remote-refresh
  "q" #'cf-emacs-remote-quit)

(define-derived-mode cf-emacs-remote-mode special-mode "File Page"
  "Read a bounded range of adjacent pages.  Page numbers start at zero."
  (buffer-disable-undo)
  (setq-local header-line-format '(:eval (cf-emacs-remote--header)))
  (add-hook 'kill-buffer-hook #'cf-emacs-remote--stop nil t)
  (add-hook 'change-major-mode-hook #'cf-emacs-remote--stop nil t))

(defun cf-emacs-remote-quit ()
  "Close the reader and its local or SSH process."
  (interactive)
  (quit-window t))

(defun cf-emacs-remote--attached-p ()
  (and (buffer-live-p cf-emacs-remote--reader)
       (eq (current-buffer)
           (buffer-local-value 'cf-emacs-remote--draft cf-emacs-remote--reader))))

(defun cf-emacs-remote--draft-header ()
  (if (not (cf-emacs-remote--attached-p))
      (concat (or cf-emacs-remote--outcome " Detached draft   Local text retained")
              "   C-c C-r Recover")
    (with-current-buffer cf-emacs-remote--reader
      (format " %s   Revision %d%s%s%s"
              (cf-emacs-remote--page-label) cf-emacs-remote--revision
              (if cf-emacs-remote--pending " (busy)" "")
              (if (memq 'edit cf-emacs-remote--features)
                  "   C-c C-c Sync to memory" "   Local only: upgrade emacs-remote")
              (if (memq 'save cf-emacs-remote--features) "   C-c C-s Review save" "")))))

(defvar-keymap cf-emacs-remote-draft-mode-map
  "C-c C-p" #'cf-emacs-remote-peer
  "C-c C-j" #'cf-emacs-ssh-peer
  "C-c C-c" #'cf-emacs-remote-sync
  "C-c C-r" #'cf-emacs-remote-recover
  "C-c C-s" #'cf-emacs-remote-review-save)

(define-derived-mode cf-emacs-remote-draft-mode fundamental-mode "Page Draft"
  "Edit the displayed range locally.  Synchronization never saves the file."
  (setq-local header-line-format '(:eval (cf-emacs-remote--draft-header)))
  (add-hook 'kill-buffer-query-functions
            (lambda ()
              (or noninteractive (not (buffer-modified-p))
                  (yes-or-no-p "Discard unsaved page draft? ")))
            nil t))

(defun cf-emacs-remote-edit ()
  "Return a separate editable buffer for the current page's memory branch.
Interactively, display that buffer.  Another page request or a refresh
detaches the draft, preserving its local text."
  (interactive)
  (unless (and cf-emacs-remote--process cf-emacs-remote--head
               (not cf-emacs-remote--pending) (not (buffer-modified-p)))
    (user-error "Expected a loaded, unchanged page"))
  (unless (and (buffer-live-p cf-emacs-remote--draft)
               (with-current-buffer cf-emacs-remote--draft
                 (cf-emacs-remote--attached-p)))
    (let ((reader (current-buffer))
          (head cf-emacs-remote--head)
          (origin (make-cf-emacs-remote--origin
                   :host cf-emacs-remote--host
                   :command cf-emacs-remote--command :opening cf-emacs-remote--opening
                   :target cf-emacs-remote--target :page cf-emacs-remote--page
                   :width cf-emacs-remote--width :start cf-emacs-remote--start
                   :size cf-emacs-remote--size
                   :bytes (cf-emacs-remote--cached cf-emacs-remote--page cf-emacs-remote--width))))
      (setq cf-emacs-remote--draft
            (generate-new-buffer (format "*Draft %s p%d*" (buffer-name) cf-emacs-remote--page)))
      (with-current-buffer cf-emacs-remote--draft
        (cf-emacs-remote-draft-mode)
        (setq cf-emacs-remote--reader reader cf-emacs-remote--origin origin)
        (let ((buffer-undo-list t)) (insert head))
        (goto-char (point-min))
        (set-buffer-modified-p
         (not (equal (cf-emacs-remote--origin-bytes origin)
                     (encode-coding-string head 'utf-8-unix)))))))
  (let ((draft cf-emacs-remote--draft))
    (when (called-interactively-p 'any) (pop-to-buffer draft))
    draft))

(defun cf-emacs-remote--delta (old new)
  "Return the changed scalar interval in OLD and replacement from NEW."
  (let ((comparison (compare-strings old nil nil new nil nil)))
    (when (eq comparison t) (user-error "No changes to synchronize"))
    (let* ((start (1- (abs comparison)))
           (back (compare-strings (reverse old) nil nil (reverse new) nil nil))
           (suffix (min (1- (abs back)) (- (min (length old) (length new)) start)))
           (body (substring new start (- (length new) suffix))))
      (list start (- (length old) suffix) body))))

(defun cf-emacs-remote--batch (old start end replacement)
  "Encode separated changes to OLD between START and END as one body.
Return nil if comparing with REPLACEMENT exceeds the native budget."
  (let ((runs (with-temp-buffer
                (insert (substring old start end))
                (internal--region-changes replacement))))
    (when (and (consp runs) (cdr runs))
      (let ((body
             (mapconcat
              (pcase-lambda (`[,a ,b ,from ,to])
                (let ((bytes (encode-coding-string
                              (substring replacement from to) 'utf-8-unix)))
                  (concat (format "%d %d %d\n" (+ start a) (+ start b) (length bytes))
                          bytes)))
              runs "")))
        (when (<= (length body) cf-emacs-remote--draft-limit)
          (concat (format "B %d %d\n" (length runs) (length body)) body))))))

(defun cf-emacs-remote--edit-frame (old new revision &optional single-only)
  "Encode changes from OLD to NEW at REVISION in one bounded frame."
  (pcase-let* ((`(,start ,end ,replacement) (cf-emacs-remote--delta old new))
               (body (encode-coding-string replacement 'utf-8-unix))
               (single (concat (format "%d %d %d\n" start end (length body)) body))
               ;; Avoid running a diff for small edits, insertions and deletions.
               (batch (and (not single-only) (>= (length body) 256) (< start end)
                           (fboundp 'internal--region-changes)
                           (cf-emacs-remote--batch old start end replacement))))
    (concat (format "E %s %d "
                    (internal--page-digest (encode-coding-string old 'utf-8-unix))
                    revision)
            (if (and batch (< (length batch) (length single))) batch single))))

(defun cf-emacs-remote-sync ()
  "Send this draft's changes to the helper's in-memory rope.
Leave the source file and the draft's modified flag untouched."
  (interactive)
  (unless (cf-emacs-remote--attached-p) (user-error "Draft is detached"))
  (unless (and enable-multibyte-characters (not (buffer-narrowed-p))
               (<= (buffer-size) cf-emacs-remote--draft-limit))
    (user-error "Expected a complete Unicode draft of at most 294912 bytes"))
  (let* ((text (cf-emacs--unicode-text (buffer-substring-no-properties
                                       (point-min) (point-max))))
         (bytes (encode-coding-string text 'utf-8-unix)))
    (when (> (length bytes) cf-emacs-remote--draft-limit)
      (user-error "Draft exceeds 294912 UTF-8 bytes"))
    (with-current-buffer cf-emacs-remote--reader
      (when cf-emacs-remote--pending (user-error "Reader busy"))
      (cf-emacs-remote--require 'edit)
      (let ((frame (cf-emacs-remote--edit-frame cf-emacs-remote--head text
                                                cf-emacs-remote--revision
                                                (not (memq 'batch cf-emacs-remote--features))))
            (expected (format "EDIT %d %s\n" (1+ cf-emacs-remote--revision)
                              (internal--page-digest bytes))))
        (internal--process-send-page-edit cf-emacs-remote--process frame)
        (setq cf-emacs-remote--sent (cons expected text)
              cf-emacs-remote--pending 'edit)
        (force-mode-line-update t)))))

(defvar-keymap cf-emacs-remote-save-mode-map
  :parent special-mode-map
  "C-c C-c" #'cf-emacs-remote-approve-save
  "q" #'cf-emacs-remote-cancel-save)

(defun cf-emacs-remote-cancel-save ()
  "Invalidate this review without sending a save request."
  (interactive)
  (setq cf-emacs-remote--approval nil)
  (when (called-interactively-p 'any) (quit-window t)))

(define-derived-mode cf-emacs-remote-save-mode special-mode "Review Range"
  "Review an acknowledged draft before replacing a file."
  (setq-local header-line-format " C-c C-c Replace file   q Leave without saving"))

(defun cf-emacs-remote--draft-matches (text)
  (and (not buffer-file-name) enable-multibyte-characters
       (not (buffer-narrowed-p)) (= (buffer-size) (length text))
       (equal text (buffer-substring-no-properties (point-min) (point-max)))))

(defun cf-emacs-remote-review-save ()
  "Show the synchronized replacement.  No write occurs until approval."
  (interactive)
  (unless (cf-emacs-remote--attached-p) (user-error "Draft is detached"))
  (let* ((draft (current-buffer))
         (reader cf-emacs-remote--reader)
         (review
          (with-current-buffer reader
            (unless cf-emacs-remote--target
              (user-error "Reopen with a prefix argument to enable reviewed saves"))
            (cf-emacs-remote--require 'save)
            (when cf-emacs-remote--pending (user-error "Reader busy"))
            (let* ((head cf-emacs-remote--head)
                   (base (cf-emacs-remote--cached cf-emacs-remote--page cf-emacs-remote--width))
                   (old (decode-coding-string base 'utf-8-unix))
                   (target cf-emacs-remote--target)
                   (version cf-emacs-remote--revision)
                   (process cf-emacs-remote--process)
                   (offset cf-emacs-remote--start))
              (unless (with-current-buffer draft (cf-emacs-remote--draft-matches head))
                (user-error "Synchronize the complete draft with C-c C-c first"))
              (pcase-let* ((`(,start ,end ,replacement) (cf-emacs-remote--delta old head))
                           (buffer (generate-new-buffer "*Review range save*")))
                (with-current-buffer buffer
                  (cf-emacs-remote-save-mode)
                  (let ((inhibit-read-only t) (print-escape-newlines t)
                        (print-escape-control-characters t) (print-length nil)
                        (print-level nil))
                    (insert (format "Replace file %S without backup\n" target)
                            (format "File bytes [%d, %d)   Revision %d\n"
                                    offset (+ offset (length base)) version)
                            (format "Changed characters [%d, %d) within range\n\n" start end)
                            (propertize (format "- %S\n" (substring old start end)) 'face 'error)
                            (propertize (format "+ %S\n" replacement) 'face 'success)))
                  (goto-char (point-min))
                  (set-buffer-modified-p nil)
                  (setq cf-emacs-remote--approval
                        (list reader process draft version (buffer-chars-modified-tick))))
                buffer)))))
    (when (called-interactively-p 'any) (pop-to-buffer review))
    review))

(defun cf-emacs-remote-approve-save ()
  "Write the exact reviewed range through its original helper session."
  (interactive)
  (unless cf-emacs-remote--approval (user-error "No pending review"))
  (pcase-let ((`(,reader ,proc ,draft ,version ,tick) cf-emacs-remote--approval))
    (unless (and (= tick (buffer-chars-modified-tick)) (not (buffer-narrowed-p))
                 (buffer-live-p reader) (buffer-live-p draft))
      (user-error "Review is stale"))
    (with-current-buffer reader
      (let ((text cf-emacs-remote--head))
        (unless (and cf-emacs-remote--target (memq 'save cf-emacs-remote--features)
                     (eq proc cf-emacs-remote--process)
                     (process-live-p proc) (not cf-emacs-remote--pending)
                     (= version cf-emacs-remote--revision)
                     (eq draft cf-emacs-remote--draft)
                     (with-current-buffer draft
                       (and (cf-emacs-remote--attached-p)
                            (cf-emacs-remote--draft-matches text))))
          (user-error "Draft or session changed since review"))
        (let ((hash (internal--page-digest (encode-coding-string text 'utf-8-unix))))
          (internal--process-send-frame proc (format "S %s %d\n" hash version))
          (setq cf-emacs-remote--pending 'save
                cf-emacs-remote--sent (cons (format "SAVED %d %s\n" version hash) text))
          (force-mode-line-update t))))
    (setq cf-emacs-remote--approval nil)
    (when (called-interactively-p 'any) (quit-window t))))

(defun cf-emacs-remote--finish-save ()
  (let ((draft cf-emacs-remote--draft) (text cf-emacs-remote--head))
    (setq cf-emacs-remote--pending nil cf-emacs-remote--saved t)
    (when (buffer-live-p draft)
      (with-current-buffer draft
        (when (cf-emacs-remote--attached-p)
          ;; Further typing belongs to the saved version, even if it
          ;; arrived while the helper was replacing the old range.
          (let* ((origin cf-emacs-remote--origin)
                 (saved (encode-coding-string text 'utf-8-unix)))
            (cl-incf (cf-emacs-remote--origin-size origin)
                     (- (length saved) (length (cf-emacs-remote--origin-bytes origin))))
            (setf (cf-emacs-remote--origin-bytes origin) saved))
          (when (cf-emacs-remote--draft-matches text)
            (set-buffer-modified-p nil))
          (setq cf-emacs-remote--outcome " Reviewed version saved   Draft detached"))))
    (cf-emacs-remote--stop)
    (message "Saved reviewed range in %s" cf-emacs-remote--target)))

(defun cf-emacs-remote--ack (chunk)
  "Check the complete revision and content digest before advancing."
  (let ((expected (car cf-emacs-remote--sent)))
    (setq cf-emacs-remote--input (concat cf-emacs-remote--input chunk))
    (unless (string-prefix-p cf-emacs-remote--input expected)
      (error "Draft revision or digest mismatch"))
    (when (equal cf-emacs-remote--input expected)
      (if (eq cf-emacs-remote--pending 'save)
          (cf-emacs-remote--finish-save)
        (setq cf-emacs-remote--head (cdr cf-emacs-remote--sent)
              cf-emacs-remote--revision (1+ cf-emacs-remote--revision)
              cf-emacs-remote--sent nil cf-emacs-remote--pending nil
              cf-emacs-remote--input "")
        (force-mode-line-update t)))))

(defun cf-emacs-remote--cached (page width)
  "Assemble the requested bytes if all pages through the last known EOF exist.
Across opens these bytes are only a candidate for a digest comparison."
  (when cf-emacs-remote--cache-size
    (let ((end (min (+ page width)
                    (max 1 (ceiling cf-emacs-remote--cache-size cf-emacs-remote--block))))
          parts)
      (when (< page end)
        (while (< page end)
          (push (alist-get page cf-emacs-remote--cache) parts)
          (setq page (1+ page)))
        (unless (memq nil parts)
          (if (cdr parts) (apply #'concat (nreverse parts)) (car parts)))))))

(defun cf-emacs-remote--remember (page size start payload)
  "Keep eight distinct pages, splitting PAYLOAD at the helper's UTF-8 boundaries."
  (let ((offset 0)
        (total (length payload))
        (entries cf-emacs-remote--cache))
    ;; Every range contains at least one page, even for an empty file.
    (cl-loop
     for end = (min total (- (* (1+ page) cf-emacs-remote--block) start))
     do (while (and (< end total) (= #x80 (logand #xc0 (aref payload end))))
          (setq end (1- end)))
        (setq entries (assq-delete-all page entries))
        (push (cons page (if (and (zerop offset) (= end total))
                             payload (substring payload offset end)))
              entries)
        (setq offset end page (1+ page))
     while (< offset total))
    (when (> (length entries) cf-emacs-remote--max-width)
      (setcdr (nthcdr (1- cf-emacs-remote--max-width) entries) nil))
    (setq cf-emacs-remote--cache entries cf-emacs-remote--cache-size size)))

(defun cf-emacs-remote--request (page width)
  "Offer a range digest or individual page digests for host validation."
  (let ((bytes (cf-emacs-remote--cached page width)))
    ;; A live session cannot change version.  Prefer one short digest
    ;; for a complete hit there, but offer individual pages on refresh.
    (setq cf-emacs-remote--delta-request
          (and cf-emacs-remote--delta-supported (> width 1)
               (or (not bytes) (not cf-emacs-remote--size))
               (cl-loop for i from page below (+ page width)
                        thereis (assq i cf-emacs-remote--cache))
               (if (and (eq cf-emacs-remote--delta-supported 'shift)
                        (not cf-emacs-remote--size) cf-emacs-remote--cache-size)
                   'shift 'delta)))
    (cond (cf-emacs-remote--delta-request
           (concat (if (eq cf-emacs-remote--delta-request 'shift)
                       (format "J %d %d %d\n" width cf-emacs-remote--cache-size page)
                     (format "D %d %d\n" width page))
                   (mapconcat (lambda (i)
                                (if-let* ((part (alist-get i cf-emacs-remote--cache)))
                                    (internal--page-digest part)
                                  (make-string 64 ?-)))
                              (number-sequence page (+ page width -1)) "")))
          (bytes (format "C %s %s%d\n" (internal--page-digest bytes)
                         (if (= width 1) "" (format "%d " width)) page))
          ((= width 1) (format "P %d\n" page))
          (t (format "W %d %d\n" width page)))))

(defun cf-emacs-remote-width (width)
  "Read WIDTH consecutive pages starting at the current page.
Navigation keeps this width.  Set it to one for single-page viewing."
  (interactive "nPages per view (1-8): ")
  (cf-emacs-remote-goto cf-emacs-remote--page width))

(defun cf-emacs-remote-goto (page &optional width)
  "Request zero-based PAGE with optional WIDTH in pages.
Keep the old text until delivery succeeds."
  (interactive "nPage (from 0): ")
  (unless cf-emacs-remote--process (user-error "Reader stopped"))
  (when (buffer-modified-p) (user-error "Page has local edits"))
  (when cf-emacs-remote--pending (user-error "Page request in progress"))
  (unless (and (natnump page) (<= page (cf-emacs-remote--last)))
    (user-error "Page outside file"))
  (setq width (or width cf-emacs-remote--width))
  (unless (and (integerp width) (<= 1 width cf-emacs-remote--max-width))
    (user-error "Expected 1 to 8 pages"))
  (when (> width 1) (cf-emacs-remote--require 'range))
  (internal--process-send-frame cf-emacs-remote--process
                                (if (memq 'cache cf-emacs-remote--features)
                                    (cf-emacs-remote--request page width)
                                  (format "P %d\n" page)))
  (cf-emacs-remote--clear-search)
  (setq cf-emacs-remote--pending page cf-emacs-remote--width width
        cf-emacs-remote--recover-from nil)
  (force-mode-line-update))

(defun cf-emacs-remote--show-hit ()
  "Highlight the last verified match using its absolute file byte offset."
  (let ((byte (1+ (- cf-emacs-remote--hit cf-emacs-remote--start))))
    (goto-char (byte-to-position byte))
    (setq cf-emacs-remote--highlight
          (make-overlay (point) (byte-to-position (+ byte (length cf-emacs-remote--query)))))
    (overlay-put cf-emacs-remote--highlight 'face 'match)))

(defun cf-emacs-remote--visible-hit (bytes from backward)
  "Return an absolute match within the displayed range, if conclusive.
FROM is a file byte offset.  Overlap searches can start inside a scalar."
  (let ((byte (1+ (- from cf-emacs-remote--start))))
    (when (and (not (buffer-narrowed-p)) (<= 1 byte (position-bytes (point-max))))
      (save-excursion
        (save-match-data
          (goto-char (byte-to-position byte))
          ;; byte-to-position rounds down.  Exclude a partial first
          ;; character in either direction.
          (when (and (not backward) (< (position-bytes (point)) byte))
            (forward-char))
          (let ((case-fold-search nil)
                (search-spaces-regexp nil)
                (text (decode-coding-string bytes 'utf-8-unix)))
            (when (if backward (search-backward text nil t) (search-forward text nil t))
              (+ cf-emacs-remote--start (1- (position-bytes (match-beginning 0)))))))))))

(defun cf-emacs-remote--find (bytes from &optional backward)
  "Search the displayed file for BYTES from FROM, optionally BACKWARD."
  (unless (and cf-emacs-remote--process cf-emacs-remote--size
               (not cf-emacs-remote--pending) (not (buffer-modified-p)))
    (user-error "Expected a loaded, unchanged page"))
  (unless (<= 1 (length bytes) 4096)
    (user-error "Expected 1 to 4096 UTF-8 bytes"))
  (let ((hit (cf-emacs-remote--visible-hit bytes from backward)))
    (unless hit
      (cf-emacs-remote--require (if backward 'reverse 'find))
      (internal--process-send-frame
       cf-emacs-remote--process
       (concat (format "%s %d %d %d\n" (if backward "R" "F")
                       cf-emacs-remote--width from (length bytes)) bytes)))
    (cf-emacs-remote--clear-search)
    (setq cf-emacs-remote--query bytes cf-emacs-remote--from from
          cf-emacs-remote--hit hit cf-emacs-remote--backward backward)
    (if hit (cf-emacs-remote--show-hit)
      (setq cf-emacs-remote--pending 'find))
    (force-mode-line-update)))

(defun cf-emacs-remote-find (text &optional beginning)
  "Search the file on its host for exact TEXT from point, including point.
With prefix BEGINNING start at byte zero.  Only a new page detaches
a draft.  SSH sends the query to the file host if needed."
  (interactive (list (read-string "Literal on file host: ") current-prefix-arg))
  (unless cf-emacs-remote--start (user-error "No page loaded"))
  (cf-emacs-remote--find
   (encode-coding-string (cf-emacs--unicode-text text) 'utf-8-unix)
   (if beginning 0 (+ cf-emacs-remote--start (1- (position-bytes (point)))))))

(defun cf-emacs-remote-find-backward (text &optional end)
  "Find the last literal TEXT ending at or before point.
With prefix END search from the end of the file.  SSH sends the query
to the file host if needed.  Only a new page detaches a draft."
  (interactive (list (read-string "Backward literal on file host: ") current-prefix-arg))
  (unless cf-emacs-remote--start (user-error "No page loaded"))
  (cf-emacs-remote--find
   (encode-coding-string (cf-emacs--unicode-text text) 'utf-8-unix)
   (if end cf-emacs-remote--size
     (+ cf-emacs-remote--start (1- (position-bytes (point))))) t))

(defun cf-emacs-remote-find-next ()
  "Find the next occurrence, including overlapping matches."
  (interactive)
  (unless cf-emacs-remote--hit (user-error "No previous match"))
  (cf-emacs-remote--find cf-emacs-remote--query (1+ cf-emacs-remote--hit)))

(defun cf-emacs-remote-find-previous ()
  "Find the preceding occurrence, including overlapping matches."
  (interactive)
  (unless cf-emacs-remote--hit (user-error "No previous match"))
  (cf-emacs-remote--find cf-emacs-remote--query
                         (+ cf-emacs-remote--hit (length cf-emacs-remote--query) -1) t))

(defun cf-emacs-remote-cancel-find ()
  "Close the searching helper and keep the current page visible."
  (interactive)
  (unless (eq cf-emacs-remote--pending 'find) (user-error "No search in progress"))
  (cf-emacs-remote--fail "Search cancelled, press r to refresh"))

(defun cf-emacs-remote--receive-find (chunk)
  "Check the search result line before accepting the following page."
  (let* ((newline (string-search "\n" chunk))
         (line (concat cf-emacs-remote--input (substring chunk 0 newline)))
         (case-fold-search nil))
    (when (> (length line) 24) (error "Oversized search result"))
    (cond
     ((not newline) (setq cf-emacs-remote--input line))
     ((equal line "MISS")
      (unless (= (1+ newline) (length chunk)) (error "Unexpected search payload"))
      (setq cf-emacs-remote--pending nil cf-emacs-remote--input "")
      (cf-emacs-remote--clear-search)
      (force-mode-line-update)
      (message "No further match"))
     ((string-match "\\`HIT \\([0-9]+\\)\\'" line)
      (let* ((hit (string-to-number (match-string 1 line)))
             (block cf-emacs-remote--block)
             (n (length cf-emacs-remote--query)))
        (unless (if cf-emacs-remote--backward
                    (<= (+ hit n) cf-emacs-remote--from)
                  (<= cf-emacs-remote--from hit (- cf-emacs-remote--size n)))
          (error "Match outside search range"))
        (when (> (+ (% hit block) n) block)
          (setq cf-emacs-remote--width (max 2 cf-emacs-remote--width)))
        (setq cf-emacs-remote--input "" cf-emacs-remote--hit hit
              cf-emacs-remote--pending (/ hit block) cf-emacs-remote--recover-from nil)
        (cf-emacs-remote--receive-page (substring chunk (1+ newline)))))
     (t (error "Invalid search result")))))

(defun cf-emacs-remote-next ()
  "Request the following page."
  (interactive)
  (cf-emacs-remote-goto (+ cf-emacs-remote--width (or cf-emacs-remote--page 0))))

(defun cf-emacs-remote-previous ()
  "Request the preceding page."
  (interactive)
  (let ((page (or cf-emacs-remote--page 0)))
    (cf-emacs-remote-goto (if (zerop page) -1 (max 0 (- page cf-emacs-remote--width))))))

(defun cf-emacs-remote--publish (page size start payload reused &optional skipped)
  (when (buffer-modified-p) (error "Page has local edits"))
  (let* ((text (cf-emacs--unicode-text (decode-coding-string payload 'utf-8-unix)))
         (inhibit-read-only t))
    (unless (equal payload (encode-coding-string text 'utf-8-unix))
      (error "Invalid UTF-8 payload"))
    (when cf-emacs-remote--hit
      (let* ((offset (- cf-emacs-remote--hit start))
             (end (+ offset (length cf-emacs-remote--query))))
        (unless (and (<= 0 offset end (length payload))
                     (equal cf-emacs-remote--query (substring payload offset end)))
          (error "Search result does not match file range"))))
    (widen)
    (erase-buffer)
    (insert text)
    (goto-char (point-min))
    (set-buffer-modified-p nil)
    (cf-emacs-remote--remember page size start payload)
    (setq cf-emacs-remote--revision (1+ cf-emacs-remote--revision)
          cf-emacs-remote--draft nil cf-emacs-remote--head text
          cf-emacs-remote--reused reused cf-emacs-remote--skipped (or skipped 0)
          cf-emacs-remote--delta-request nil
          cf-emacs-remote--page page cf-emacs-remote--size size
          cf-emacs-remote--start start cf-emacs-remote--input ""
          cf-emacs-remote--pending nil)
    (cf-emacs-remote--release-opening)
    (when cf-emacs-remote--hit (cf-emacs-remote--show-hit))
    (force-mode-line-update t)))

(defun cf-emacs-remote--receive-caps (chunk)
  "Parse the bounded first line before accepting any page data."
  (let* ((newline (string-search "\n" chunk))
         (line (concat cf-emacs-remote--input (substring chunk 0 newline)))
         (case-fold-search nil))
    (when (> (length line) 127) (error "Oversized helper capabilities"))
    (if (not newline)
        (setq cf-emacs-remote--input line)
      (unless (string-match-p "\\`CAPS 2\\(?: [a-z][a-z0-9-]*\\)*\\'" line)
        (error "Invalid helper capabilities"))
      ;; Never intern arbitrary input from the file host.  Save permission
      ;; also requires an explicit local request when opening the viewer.
      (let ((names (cddr (split-string line))))
        (setq cf-emacs-remote--features
              (append '(page range cache edit)
                      (cl-loop for feature in '(batch find reverse delta shift save)
                               when (and (member (symbol-name feature) names)
                                         (or (not (eq feature 'save)) cf-emacs-remote--target))
                               collect feature))))
      (setq cf-emacs-remote--input "" cf-emacs-remote--protocol 2
            cf-emacs-remote--delta-supported
            (and (memq 'delta cf-emacs-remote--features)
                 (if (memq 'shift cf-emacs-remote--features) 'shift 'delta)))
      (when (and cf-emacs-remote--delta-request
                 (or (not cf-emacs-remote--delta-supported)
                     (and (eq cf-emacs-remote--delta-request 'shift)
                          (not (eq cf-emacs-remote--delta-supported 'shift)))))
        (error "Helper lost delta support, press r to reopen"))
      (cf-emacs-remote--release-opening)
      (cf-emacs-remote--receive-page (substring chunk (1+ newline))))))

(defun cf-emacs-remote--receive (chunk)
  (cond
   ((eq cf-emacs-remote--protocol 'opening) (cf-emacs-remote--receive-caps chunk))
   ((memq cf-emacs-remote--pending '(edit save)) (cf-emacs-remote--ack chunk))
   ((eq cf-emacs-remote--pending 'find) (cf-emacs-remote--receive-find chunk))
   (t (cf-emacs-remote--receive-page chunk))))

(defun cf-emacs-remote--delta-parts (page size start bytes lengths)
  "Convert signed LENGTHS into cached strings and literal byte counts."
  (let* ((block cf-emacs-remote--block)
         (end (min (+ page cf-emacs-remote--width) (ceiling size block)))
         (pos start) parts)
    (unless (and cf-emacs-remote--delta-request (memq 'delta cf-emacs-remote--features)
                 (= (length lengths) (- end page)) (cl-some #'cl-minusp lengths))
      (error "Unexpected delta response"))
    (dolist (n lengths)
      (let ((part (if (< n 0) (alist-get page cf-emacs-remote--cache) n)))
        (when (or (zerop n) (and (< n 0) (/= (- n) (length part))))
          (error "Invalid delta page"))
        (push part parts))
      (setq pos (+ pos (abs n)) page (1+ page))
      (let ((limit (min size (* page block))))
        (unless (<= (if (= limit size) limit (- limit 3)) pos limit)
          (error "Invalid delta boundary"))))
    (unless (= pos (+ start bytes)) (error "Invalid delta length"))
    (nreverse parts)))

(defun cf-emacs-remote--move-parts (page bytes offsets)
  "Check nonoverlapping cache placements and fill gaps with literal counts."
  (unless (and (eq cf-emacs-remote--delta-request 'shift)
               (memq 'shift cf-emacs-remote--features)
               (= (length offsets) cf-emacs-remote--width))
    (error "Unexpected shifted response"))
  (let ((pos 0) parts)
    (dolist (at offsets)
      (unless (= at -1)
        (let ((part (alist-get page cf-emacs-remote--cache)))
          (unless (and (length> part 0) (<= pos at (+ at (length part)) bytes))
            (error "Invalid cached span"))
          (when (> at pos) (push (- at pos) parts))
          (push part parts)
          (setq pos (+ at (length part)))))
      (setq page (1+ page)))
    (unless parts (error "No cached spans"))
    (when (< pos bytes) (push (- bytes pos) parts))
    (nreverse parts)))

(defun cf-emacs-remote--finish-body (body wire)
  "Reconstruct a full range from WIRE and verify it before publication."
  (let ((parts (cf-emacs-remote--body-parts body))
        (payload wire) (offset 0))
    (when parts
      (setq payload
            (mapconcat (lambda (part)
                         (if (stringp part) part
                           (substring wire offset (setq offset (+ offset part)))))
                       parts ""))
      (unless (equal (internal--page-digest payload) (cf-emacs-remote--body-digest body))
        (error "Delta digest mismatch")))
    (cf-emacs-remote--publish
     (cf-emacs-remote--body-page body) (cf-emacs-remote--body-size body)
     (cf-emacs-remote--body-start body) payload (and parts (zerop (length wire)))
     (- (length payload) (length wire)))))

(defun cf-emacs-remote--receive-body (chunk)
  "Collect fragments without recopying the entire prefix at each read."
  (let* ((body cf-emacs-remote--incoming)
         (left (- (cf-emacs-remote--body-remaining body) (length chunk))))
    (when (< left 0) (error "Oversized page body"))
    (unless (zerop (length chunk))
      (push chunk (cf-emacs-remote--body-chunks body)))
    (setf (cf-emacs-remote--body-remaining body) left)
    (when (zerop left)
      (setq cf-emacs-remote--incoming nil)
      (cf-emacs-remote--finish-body
       body (mapconcat #'identity (nreverse (cf-emacs-remote--body-chunks body)) "")))))

(defun cf-emacs-remote--receive-page (chunk)
  "Validate framed bytes before replacing the displayed range."
  (unless cf-emacs-remote--pending (error "Unexpected page data"))
  (if cf-emacs-remote--incoming
      (cf-emacs-remote--receive-body chunk)
    (let* ((newline (string-search "\n" chunk))
           (header-size (+ (length cf-emacs-remote--input) (or newline (length chunk)))))
      (when (> header-size (if cf-emacs-remote--delta-request 192 127))
        (error "Oversized page header"))
      (setq cf-emacs-remote--input
            (concat cf-emacs-remote--input (substring chunk 0 newline)))
      (when newline
        (let ((header cf-emacs-remote--input)
              (case-fold-search nil))
          (unless (string-match-p
                   (if (or (string-prefix-p "PART " header) (string-prefix-p "MOVE " header))
                       (rx bos (or "PART" "MOVE") (= 4 " " (+ digit))
                           " " (= 64 (any "0-9a-f")) (** 1 8 " " (? "-") (+ digit)) eos)
                     (rx bos (or "ER1" "SAME") (= 4 " " (+ digit)) eos))
                   header)
            (error "Invalid page header"))
          (pcase-let* ((`(,tag ,p ,s ,a ,b . ,extra) (split-string header))
                       (`(,page ,size ,start ,bytes)
                        (mapcar #'string-to-number (list p s a b)))
                       (same (equal tag "SAME"))
                       (lengths (mapcar #'string-to-number (cdr extra)))
                       (width cf-emacs-remote--width)
                       (cached (and same (cf-emacs-remote--cached page width)))
                       (nominal (* page cf-emacs-remote--block))
                       (limit (min size (+ nominal (* width cf-emacs-remote--block))))
                       (received (- (length chunk) newline 1)))
            (unless (and (= page cf-emacs-remote--pending)
                         (<= size #x7fffffffffffffff)
                         (or (not cf-emacs-remote--size) (= size cf-emacs-remote--size))
                         (or (< nominal size) (= nominal size 0))
                         (<= (- nominal 3) start nominal)
                         (<= (if (= limit size) limit (- limit 3)) (+ start bytes) limit)
                         (or (> bytes 0) (zerop size))
                         (if same
                             (and (memq 'cache cf-emacs-remote--features)
                                  (not cf-emacs-remote--hit)
                                  (not cf-emacs-remote--delta-request) cached
                                  (zerop received) (= bytes (length cached)))
                           (<= received bytes)))
              (error "Invalid page range"))
            (if same
                (cf-emacs-remote--publish page size start cached t)
              (let ((parts (cond ((equal tag "MOVE")
                                  (cf-emacs-remote--move-parts page bytes lengths))
                                 (lengths
                                  (cf-emacs-remote--delta-parts page size start bytes lengths)))))
                (setq cf-emacs-remote--incoming
                      (make-cf-emacs-remote--body
                       :page page :size size :start start :digest (car extra) :parts parts
                       :remaining (if parts (cl-loop for part in parts
                                                     when (integerp part) sum part)
                                    bytes))))
              (cf-emacs-remote--receive-body (substring chunk (1+ newline))))))))))

(defun cf-emacs-remote--exit (proc)
  ;; Only an explicit protocol rejection before any response to the
  ;; opening read may retry.  Never replay a draft, search or save.
  (if (and (eq cf-emacs-remote--protocol 'opening)
           (equal cf-emacs-remote--input "")
           (eq (process-status proc) 'exit) (= 1 (process-exit-status proc)))
      (if (> cf-emacs-remote--width 1)
          (cf-emacs-remote--fail "Upgrade emacs-remote for multi-page ranges")
        (let ((source cf-emacs-remote--recover-from))
          (cf-emacs-remote--start-session cf-emacs-remote--pending t)
          (setq cf-emacs-remote--recover-from source)))
    (cf-emacs-remote--report-exit proc)))

(defun cf-emacs-remote--report-exit (proc)
  (let ((detail (process-get cf-emacs-remote--stderr 'diagnostics)))
    (when (and (eq cf-emacs-remote--pending 'save)
               (eq (process-status proc) 'exit)
               (memq (process-exit-status proc) '(4 8 10 11)))
      (setq cf-emacs-remote--pending nil)
      (when (buffer-live-p cf-emacs-remote--draft)
        (with-current-buffer cf-emacs-remote--draft
          (setq cf-emacs-remote--outcome " Save rejected   Local draft retained"))))
    (cf-emacs-remote--fail
     (if (eq (process-status proc) 'signal) "Reader interrupted"
       (pcase (process-exit-status proc)
         (1 "Protocol rejected. Upgrade emacs-remote and refresh")
         (2 "Cannot open file") (3 "Expected a regular file")
         (4 "File changed, press r to refresh") (5 "Invalid UTF-8 page")
         (6 "File I/O error") (7 "Page outside file")
         (8 "Stale draft revision or digest") (9 "Invalid draft edit")
         (10 "Unsafe or read-only save target") (11 "Staging or replacement failed")
         (_ (if detail (string-trim detail) "Reader exited unexpectedly")))))))

(defun cf-emacs-remote--start-session (page &optional legacy)
  "Open PAGE, using only single-page reads on a LEGACY retry."
  (cf-emacs-remote--stop legacy)
  (setq cf-emacs-remote--size nil cf-emacs-remote--failure nil
        cf-emacs-remote--saved nil cf-emacs-remote--pending page)
  (if (and (not legacy) cf-emacs-remote--host
           (member cf-emacs-remote--host cf-emacs-remote-serial-hosts))
      (let ((queue (gethash cf-emacs-remote--host cf-emacs-remote--queues)))
        ;; A fresh identity prevents an old timer from starting a later open.
        (setq cf-emacs-remote--ticket (list (current-buffer)))
        (puthash cf-emacs-remote--host (nconc queue (list cf-emacs-remote--ticket))
                 cf-emacs-remote--queues)
        (if queue (force-mode-line-update)
          (cf-emacs-remote--launch page nil)))
    (cf-emacs-remote--launch page legacy)))

(defun cf-emacs-remote--launch (page legacy)
  "Start the actual helper for PAGE, retaining the slot on a LEGACY retry."
  (let ((buffer (current-buffer))
        (command (if (and legacy cf-emacs-remote--target)
                     (append (butlast cf-emacs-remote--command) '("--stdio"))
                   cf-emacs-remote--command))
        (frame (if legacy
                   (concat "ER1" (substring cf-emacs-remote--opening 3) (format "P %d\n" page))
                 (concat cf-emacs-remote--opening
                         (cf-emacs-remote--request page cf-emacs-remote--width)))))
    (condition-case err
        (progn
          (setq cf-emacs-remote--delta-supported nil
                cf-emacs-remote--protocol (if legacy 1 'opening)
                cf-emacs-remote--features (and legacy '(page))
                cf-emacs-remote--stderr
                (make-pipe-process :name "page-stderr" :buffer nil :coding 'utf-8-unix
                                   :filter #'cf-emacs--diagnostics :sentinel #'ignore
                                   :noquery t)
                cf-emacs-remote--process
                (make-process
                 :name "page-reader" :buffer nil :command command
                 :connection-type 'pipe :coding 'no-conversion :noquery t
                 :stderr cf-emacs-remote--stderr
                 :filter (lambda (proc chunk)
                           (when (buffer-live-p buffer)
                             (with-current-buffer buffer
                               (when (eq proc cf-emacs-remote--process)
                                 (condition-case err
                                     (cf-emacs-remote--receive chunk)
                                   (error (cf-emacs-remote--fail (error-message-string err))))))))
                 :sentinel (lambda (proc _)
                             (when (and (buffer-live-p buffer)
                                        (memq (process-status proc) '(signal exit)))
                               (with-current-buffer buffer
                                 (when (eq proc cf-emacs-remote--process)
                                   (cf-emacs-remote--exit proc)))))))
          (internal--process-send-frame cf-emacs-remote--process frame)
          (force-mode-line-update))
      (error
       (cf-emacs-remote--fail (error-message-string err))
       (signal (car err) (cdr err))))))

(defun cf-emacs-remote-refresh (&optional first)
  "Reopen the file at this page, or page zero with prefix FIRST.
Retain the old display until the new file version answers."
  (interactive "P")
  (unless cf-emacs-remote--command (user-error "No file session"))
  (when (buffer-modified-p) (user-error "Page has local edits"))
  (when cf-emacs-remote--pending (user-error "Page request in progress"))
  (cf-emacs-remote--start-session (if first 0 (or cf-emacs-remote--page 0))))

(defun cf-emacs-remote--open (command path page label &optional target host)
  "Launch COMMAND and return a new read-only buffer for PATH at PAGE."
  (unless (and (string-prefix-p "/" path) (not (string-search "\0" path))
               (natnump page) (<= page #x7fffffffffffffff))
    (user-error "Expected absolute path and nonnegative page"))
  (let* ((bytes (encode-coding-string (cf-emacs--unicode-text path) 'utf-8-unix))
         (opening (concat (format "ER2 %d\n" (length bytes)) bytes)))
    (when (> (length bytes) 16384) (user-error "Path exceeds 16384 bytes"))
    (cf-emacs-remote--open-frame command opening page 1 label target host)))

(defun cf-emacs-remote--open-frame (command opening page width label target &optional host)
  (let ((buffer (generate-new-buffer (format "*Pages %s*" label))) ready)
    (unwind-protect
        (with-current-buffer buffer
          (cf-emacs-remote-mode)
          (setq cf-emacs-remote--host host
                cf-emacs-remote--command command cf-emacs-remote--opening opening
                cf-emacs-remote--target target cf-emacs-remote--width width)
          (cf-emacs-remote--start-session page)
          (setq ready buffer))
      (unless ready (kill-buffer buffer)))))

(defun cf-emacs-view-large-file (file &optional page editable)
  "Open local UTF-8 FILE at zero-based PAGE.
With prefix EDITABLE, allow explicitly reviewed saves."
  (interactive (list (read-file-name "Local UTF-8 file: " nil nil t) nil current-prefix-arg))
  (unless (cf-emacs-capability-p 'paged-file) (user-error "Page reader unavailable"))
  (when (file-remote-p (expand-file-name file))
    (user-error "Use cf-emacs-remote-view for SSH"))
  (let ((buffer (cf-emacs-remote--open
                 (list (expand-file-name "emacs-remote" exec-directory) (if editable "--edit" "--stdio"))
                 (expand-file-name file) (or page 0) (file-name-nondirectory file)
                 (and editable (expand-file-name file)))))
    (when (called-interactively-p 'any) (pop-to-buffer buffer))
    buffer))

(defun cf-emacs-remote--ssh (host)
  "Build the fixed SSH prefix for HOST.  Append only constant commands."
  (let ((case-fold-search nil))
    (unless (and (stringp host) (string-match-p "\\`[A-Za-z0-9][A-Za-z0-9_.@-]*\\'" host))
      (user-error "Expected a host alias or user@host")))
  (list (or (executable-find "ssh") (user-error "SSH unavailable"))
        "-T" "-a" "-x" "-oBatchMode=yes" "-oClearAllForwardings=yes"
        "-oStrictHostKeyChecking=yes" "--" host))

(defun cf-emacs-remote-view (host path &optional page editable)
  "Open absolute UTF-8 PATH on a configured SSH HOST at zero-based PAGE.
Requires an already trusted host key, noninteractive authentication and
emacs-remote on the remote PATH.  With prefix EDITABLE, allow reviewed saves."
  (interactive (list (read-string "SSH host alias: ") (read-string "Absolute remote path: ")
                     nil current-prefix-arg))
  (unless (cf-emacs-capability-p 'ssh-page-client) (user-error "SSH client unavailable"))
  (let* ((host (substring-no-properties host))
         (command (append (cf-emacs-remote--ssh host)
                          (list "emacs-remote" (if editable "--edit" "--stdio"))))
         (buffer (cf-emacs-remote--open
                  command path (or page 0) (concat host ":" path)
                  (and editable (concat host ":" path)) host)))
    (when (called-interactively-p 'any) (pop-to-buffer buffer))
    buffer))

(provide 'cf-emacs-remote)
;;; cf-emacs-remote.el ends here
