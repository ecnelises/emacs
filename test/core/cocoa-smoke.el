;;; cocoa-smoke.el --- Run in an isolated graphical process -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'ert)
(require 'cl-lib)

(ert-deftest core-cocoa-file-panel ()
  (should (cf-emacs-capability-p 'async-file-panel))
  (dolist (mode '(native cancel delete save save-delete))
    (let ((frame (make-frame)) results tick)
      (unwind-protect
          (with-selected-frame frame
            (redisplay t)
            (cf-emacs-read-file-panel-async
             (lambda (path) (push path results)) temporary-file-directory
             (and (memq mode '(save save-delete)) "草稿.txt"))
            (should-error (cf-emacs-read-file-panel-async #'ignore) :type 'user-error)
            (garbage-collect)
            (run-at-time 0.05 nil (lambda () (setq tick t)))
            (with-timeout (4 (ert-fail "Sheet did not appear"))
              (while (not (and tick (core-cocoa-sheet-probe)))
                (accept-process-output nil 0.02)))
            (should-not results)
            (pcase mode
              ('native (should (core-cocoa-sheet-probe t)))
              ('cancel (cf-emacs-cancel-file-panel))
              ('save (should (equal (core-cocoa-sheet-probe t) "草稿.txt")))
              ((or 'delete 'save-delete) (delete-frame frame t)))
            (with-timeout (4 (ert-fail "Sheet did not close"))
              (while (or (null results) (core-cocoa-sheet-probe))
                (accept-process-output nil 0.02)))
            (should-not cf-emacs--panel-timer)
            (should (equal results '(nil))))
        (cf-emacs-cancel-file-panel)
        (when (frame-live-p frame) (delete-frame frame t))))))

(ert-deftest core-cocoa-file-panel-commands ()
  (let ((use-dialog-box t) (use-file-dialog t))
    (should (eq (lookup-key menu-bar-file-menu [open-file]) 'ns-open-file-using-panel))
    (should (eq (lookup-key menu-bar-file-menu [write-file]) 'ns-write-file-using-panel))
    (let ((use-file-dialog nil))
      (should (eq (lookup-key menu-bar-file-menu [write-file]) 'write-file))))
  (let* ((dir (file-name-as-directory (make-temp-file "panel" t)))
         (target (expand-file-name "副本.txt" dir))
         (source (generate-new-buffer "draft"))
         (other (current-buffer))
         callback suggested saved)
    (unwind-protect
        (save-window-excursion
          (cl-letf (((symbol-function 'cf-emacs-read-file-panel-async)
                     (lambda (fn _dir &optional name)
                       (setq callback fn suggested name)))
                    ((symbol-function 'ns-read-file-name)
                     (lambda (&rest _) (ert-fail "Blocking panel"))))
            (switch-to-buffer source)
            (setq-local default-directory dir buffer-file-coding-system 'utf-8-unix)
            (call-interactively (lookup-key global-map [?\s-S]))
            (should (equal suggested (buffer-name)))
            (insert "测试\n")
            (funcall callback target)
            (should-not (file-exists-p target))
            (ns-write-file-using-panel)
            (funcall callback nil)
            (should-not buffer-file-name)
            (ns-write-file-using-panel)
            (switch-to-buffer other)
            ;; Visiting a .txt file can reset buffer-local hooks.
            (let ((after-save-hook (list (lambda () (setq saved (current-buffer))))))
              (funcall callback target))
            (should (eq saved source))
            (should (eq (current-buffer) other))
            (should-not (buffer-modified-p source))
            (with-temp-buffer
              (insert-file-contents target)
              (should (equal (buffer-string) "测试\n")))
            (switch-to-buffer source)
            (call-interactively (lookup-key global-map [?\s-o]))
            (should-not suggested)
            (switch-to-buffer other)
            (funcall callback target)
            (should (eq (current-buffer) other))))
      (when (buffer-live-p source)
        (with-current-buffer source (set-buffer-modified-p nil))
        (kill-buffer source))
      (delete-directory dir t))))

(ert-deftest core-cocoa-toolbar ()
  (let* ((frame (selected-frame))
         (lines (frame-parameter frame 'tool-bar-lines))
         (tool-bar-mode nil)
         (frame-inhibit-implied-resize '(tool-bar-lines)))
    (unwind-protect
        (progn
          (set-frame-parameter frame 'tool-bar-lines 0)
          (dolist (state '(nil fullheight maximized))
            ;; Zoom alone must prevent a height change even without
            ;; an explicit resize restriction.
            (setq frame-inhibit-implied-resize (unless state '(tool-bar-lines)))
            (set-frame-parameter frame 'fullscreen state)
            (redisplay t)
            (let ((rect (core-cocoa-zoom-probe)))
              (dotimes (_ 2)
                (ns-toggle-toolbar frame)
                (redisplay t)
                (should (> (core-cocoa-zoom-probe 'toolbar) 0))
                (should (equal rect (core-cocoa-zoom-probe)))
                (should (eq state (frame-parameter frame 'fullscreen)))
                (ns-toggle-toolbar frame)
                (redisplay t)
                (should-not (core-cocoa-zoom-probe 'toolbar))
                (should (eq state (frame-parameter frame 'fullscreen)))
                (should (equal rect (core-cocoa-zoom-probe)))
                (should-not tool-bar-mode)))))
      (set-frame-parameter frame 'fullscreen nil)
      (set-frame-parameter frame 'tool-bar-lines lines))))

(defconst core-cocoa-gif-file
  (expand-file-name "../data/image/black.gif" (file-name-directory load-file-name)))

(ert-deftest core-cocoa-image-cache ()
  (let* ((image (list 'image :type 'gif :file core-cocoa-gif-file :margin 2))
         (initial (image-cache-size))
         (size (image-size image t))
         (loaded (image-cache-size)))
    (unwind-protect
        (progn
          (should (> loaded initial))
          (should (equal size (image-size (copy-tree image) t)))
          (should (= loaded (image-cache-size)))
          ;; Timer updates can add or replace these keys in any position.
          (setcdr image (append (list :animate-position 1 :animate-buffer (current-buffer))
                                (cdr image) (list :animate-tardiness 0.1)))
          (should (equal size (image-size image t)))
          (should (= loaded (image-cache-size)))
          ;; Include the returned size pair and interpreter overhead,
          ;; but reject reconstruction of even one pair of properties.
          (let ((gc-cons-threshold most-positive-fixnum) samples allocated)
            (dotimes (_ 7)
              (let ((before (car (memory-use-counts))) (start (current-time)))
                (dotimes (_ 2000) (image-size image t))
                (push (* 1000 (float-time (time-since start))) samples)
                (setq allocated (- (car (memory-use-counts)) before))))
            (princ (format "Cached image 2000 reads %.3f ms %d conses\n"
                           (nth 3 (sort samples #'<)) allocated)
                   'external-debugging-output)
            (should (< allocated 8000)))
          (setf (plist-get (cdr image) :animate-position) 42)
          (image-flush (copy-tree image))
          (should (= initial (image-cache-size)))
          (should (equal size (image-size image t)))
          (should (= loaded (image-cache-size))))
      (image-flush image))))

(ert-deftest core-cocoa-toolbar-symbols ()
  (let ((frame-inhibit-implied-resize t))
    (should-not tool-bar-mode)
    (should-not (core-cocoa-zoom-probe 'toolbar))
    (unwind-protect
        (save-window-excursion
          (with-temp-buffer
            (switch-to-buffer (current-buffer))
            (tool-bar-mode 1)
            (redisplay t)
            (let ((count (core-cocoa-zoom-probe 'toolbar))
                  (symbols (core-cocoa-zoom-probe 'toolbar-symbols)))
              (should (> count 0))
              (when symbols
                (should (>= symbols 6))
                (use-local-map (make-sparse-keymap))
                (define-key (current-local-map) [tool-bar cf-symbol]
                            '(menu-item "Test symbol" ignore :ns-symbol "star"))
                (define-key (current-local-map) [tool-bar cf-fallback]
                            `(menu-item "Fallback" ignore
                                        :ns-symbol "org.gnu.emacs.nonexistent"
                                        :image (image :type gif :file ,core-cocoa-gif-file)))
                (force-mode-line-update)
                (redisplay t)
                (should (= (+ 2 count) (core-cocoa-zoom-probe 'toolbar)))
                (should (= (1+ symbols) (core-cocoa-zoom-probe 'toolbar-symbols)))))))
      (tool-bar-mode -1)
      (redisplay t))
    (should-not (core-cocoa-zoom-probe 'toolbar))))

(ert-deftest core-cocoa-toolbar-twins ()
  (let ((frame-inhibit-implied-resize t)
        (lines (frame-parameter nil 'tool-bar-lines)))
    (unwind-protect
        (save-window-excursion
          (set-frame-parameter nil 'tool-bar-lines 1)
          (with-temp-buffer
            (switch-to-buffer (current-buffer))
            (use-local-map (make-sparse-keymap))
            (dolist (symbol '("star" nil "star"))
              (dolist (active '(cf-first cf-second))
                (let ((help (if (eq active 'cf-first) "Second" "Updated")))
                  (dolist (key '(cf-first cf-second))
                    (let ((first (eq key 'cf-first)))
                      (define-key (current-local-map) (vector 'tool-bar key)
                                  `(menu-item "Twin" ,(if first 'forward-char 'backward-char)
                                              :label "Twin"
                                              :image (image :type gif :file ,core-cocoa-gif-file)
                                              :ns-symbol ,symbol
                                              :enable ,(eq key active)
                                              :help ,(if first "First" help)))))
                  (force-mode-line-update)
                  (redisplay t)
                  (let* ((items (core-cocoa-zoom-probe 'toolbar-twins))
                         (tips (mapcar #'cdr items))
                         (first (eq active 'cf-first)))
                    (should (= 2 (length items)))
                    (should-not (= (caar items) (caadr items)))
                    ;; Tooltips can include an appended key binding.
                    (should (string-prefix-p "First" (cadr (assq first tips))))
                    (should (string-prefix-p help (cadr (assq (not first) tips)))))
                  (should (core-cocoa-zoom-probe 'toolbar-activate))
                  (should (eq (read-event nil nil 2) 'tool-bar))
                  (should (eq (car-safe (read-event nil nil 2)) active)))))))
      (set-frame-parameter nil 'tool-bar-lines lines))))

(ert-deftest core-cocoa-toolbar-rebuild ()
  (let* ((frame (selected-frame))
         (lines (frame-parameter frame 'tool-bar-lines))
         (frame-inhibit-implied-resize t)
         visible count)
    (unwind-protect
        (save-window-excursion
          (set-frame-parameter frame 'tool-bar-lines 1)
          (with-temp-buffer
            (switch-to-buffer (current-buffer))
            (use-local-map (make-sparse-keymap))
            (define-key (current-local-map) [tool-bar cf-sample]
                        `(menu-item "Sample" ignore
                                    :image (image :type gif :file ,core-cocoa-gif-file)
                                    :visible (funcall ',(lambda () visible))
                                    :enable (progn (garbage-collect) t)))
            (dolist (state '(nil t t nil nil t nil))
              (setq visible state)
              (force-mode-line-update)
              (redisplay t)
              (let ((items (core-cocoa-zoom-probe 'toolbar)))
                (unless count (setq count items))
                (should (> count 0))
                (should (= items (+ count (if visible 1 0))))))))
      (set-frame-parameter frame 'tool-bar-lines lines))))

(ert-deftest core-cocoa-toolbar-local ()
  (let* ((first (selected-frame))
         (lines (frame-parameter first 'tool-bar-lines))
         (frame-inhibit-implied-resize t)
         (default-frame-alist '((tool-bar-lines . 0)))
         (tool-bar-mode nil)
         (other (make-frame '((visibility . nil)))))
    (unwind-protect
        (progn
          (set-frame-parameter first 'tool-bar-lines 0)
          (ns-toggle-toolbar other)
          (should (= 1 (frame-parameter other 'tool-bar-lines)))
          (should (= 0 (frame-parameter first 'tool-bar-lines)))
          (should (= 0 (alist-get 'tool-bar-lines default-frame-alist)))
          (should-not tool-bar-mode)
          (ns-toggle-toolbar other)
          (should (= 0 (frame-parameter other 'tool-bar-lines))))
      (delete-frame other t)
      (set-frame-parameter first 'tool-bar-lines lines))))

(ert-deftest core-cocoa-zoom ()
  (let* ((frame (selected-frame))
         (original (frame-parameters frame))
         (frame-resize-pixelwise t)
         (ns-auto-hide-menu-bar nil))
    (unwind-protect
        (progn
          (set-frame-size frame 50 14)
          (redisplay t)
          (pcase-let* ((`(,x ,y ,w ,h ,sx ,sy ,sw ,sh) (core-cocoa-zoom-probe))
                       (start (list x y w h))
                       (tall (list x sy w sh))
                       (wide (list sx y sw h))
                       (full (list sx sy sw sh)))
            (should (< w sw))
            (should (< h sh))
            (dolist (step `((fullheight ,tall) (maximized ,full) (nil ,start)))
              (should (equal (cl-subseq (core-cocoa-zoom-probe t) 0 4)
                             (cadr step)))
              (should (eq (frame-parameter frame 'fullscreen) (car step))))
            (dolist (step `((fullwidth ,wide) (fullheight ,tall)
                            (maximized ,full) (fullwidth ,wide) (nil ,start)))
              (set-frame-parameter frame 'fullscreen (car step))
              (redisplay t)
              (should (equal (cl-subseq (core-cocoa-zoom-probe) 0 4)
                             (cadr step)))
              (should (eq (frame-parameter frame 'fullscreen) (car step))))))
      (set-frame-parameter frame 'fullscreen nil)
      (set-frame-size frame (alist-get 'width original) (alist-get 'height original))
      (set-frame-position frame (alist-get 'left original) (alist-get 'top original)))))

(ert-deftest core-cocoa-appearance ()
  (require 'cf-emacs-refactoring)
  (should (cf-emacs-capability-p 'cocoa-appearance))
  (let* ((initial toolkit-theme)
         (opposite (if (eq initial 'dark) 'light 'dark))
         (window (selected-frame))
         (pinned (make-frame `((visibility . nil) (ns-appearance . ,initial))))
         (themes custom-enabled-themes)
         (calls nil)
         (toolkit-theme-set-functions
          (list (lambda (theme) (push (list theme toolkit-theme) calls)))))
    (unwind-protect
        (progn
          (should (memq initial '(light dark)))
          (should (eq initial (ns-effective-appearance window)))
          (core-cocoa-set-appearance opposite)
          (core-cocoa-set-appearance opposite)
          (should-not calls)
          (garbage-collect)
          (read-event nil nil 0.1)
          (should (equal calls (list (list opposite opposite))))
          ;; AppKit can deliver the application change before the window
          ;; inherits it, especially immediately after a zoom transition.
          (let ((deadline (+ (float-time) 1)))
            (while (and (not (eq opposite (ns-effective-appearance window)))
                        (< (float-time) deadline))
              (read-event nil nil 0.02)))
          (should (eq opposite (ns-effective-appearance window)))
          (should (eq initial (ns-effective-appearance pinned)))
          (set-frame-parameter pinned 'ns-appearance opposite)
          (should (eq opposite (ns-effective-appearance pinned)))
          (core-cocoa-set-appearance initial)
          (read-event nil nil 0.1)
          (should (equal calls (list (list initial initial)
                                    (list opposite opposite))))
          (should (eq opposite (ns-effective-appearance pinned)))
          (set-frame-parameter pinned 'ns-appearance nil)
          (should (eq initial (ns-effective-appearance pinned)))
          (should (equal themes custom-enabled-themes)))
      (core-cocoa-set-appearance nil)
      (read-event nil nil 0.05)
      (delete-frame pinned t))))

(ert-deftest core-cocoa-text-ranges ()
  (skip-unless (eq window-system 'ns))
  (save-window-excursion
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (insert "X😀中e\u0301😺Y")
      ;; Leave the gap between the two supplementary characters.
      (goto-char 4)
      (insert ".")
      (delete-char -1)
      (narrow-to-region 2 7)
      (setq mark-active nil)
      (should (equal (ns-text-input-range) '(3 . 0)))
      (set-mark 7)
      (setq mark-active t)
      (should (equal (ns-text-input-range) '(3 . 4)))
      (should (equal (ns-accessibility-text nil t) "e\u0301😺"))
      (exchange-point-and-mark)
      (should (equal (ns-text-input-range) '(3 . 4)))
      (set-marker (mark-marker) 1)
      (should (equal (ns-text-input-range) '(0 . 7)))
      (with-temp-buffer
        (insert "Wrong buffer")
        (should (equal (ns-accessibility-text) "😀中e\u0301😺"))
        (should (equal (ns-accessibility-text nil t) "😀中e\u0301😺")))
      (set-marker (mark-marker) nil)
      (should (equal (ns-text-input-range) '(7 . 0)))
      (should (equal (ns-accessibility-text nil t) "")))))

(ert-deftest core-cocoa-deferred-input ()
  (skip-unless (eq window-system 'ns))
  (save-window-excursion
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (internal--buffer-snapshot)
      (let ((text "前𠀀か\u3099한"))
        (insert (concat (make-string 32764 ?x) text (make-string 350000 ?字)))
        (narrow-to-region 32765 (+ 32765 (length text)))
        (goto-char (1+ (point-min)))
        (with-temp-buffer
          (insert "not the selected buffer")
          (should (equal (ns-text-input-substring 2 4) '(1 5 "𠀀か\u3099한")))
          (should (equal (ns-accessibility-text) text)))
        (should (internal--buffer-view-deferred-p))))))

(ert-deftest core-cocoa-input-substrings ()
  (skip-unless (eq window-system 'ns))
  (save-window-excursion
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (let* ((text "😀中e\u0301😺\0a𝄞𠀀葛\U000e0100か\u3099한")
             (offsets (vconcat (cons 0 (cl-loop with n = 0 for c across text
                                                  collect (cl-incf n (if (> c #xffff) 2 1))))))
             (units (aref offsets (length text))))
        (insert "X" text "Y")
        (internal--buffer-snapshot)
        (narrow-to-region 2 (1- (point-max)))
        (dotimes (gap (1+ (length text)))
          (goto-char (+ gap (point-min)))
          (insert ".")
          (delete-char -1)
          (should (equal (ns-text-input-range) (cons (aref offsets gap) 0)))
          (dotimes (start (+ units 2))
            (dotimes (len (+ units 2))
              (let* ((end (min units (+ start len)))
                     (expected
                      (when (and (> len 0) (< start units))
                        (let ((first (cl-position-if (lambda (n) (<= n start))
                                                     offsets :from-end t))
                              (last (cl-position-if (lambda (n) (>= n end)) offsets)))
                          (list (aref offsets first)
                                (- (aref offsets last) (aref offsets first))
                                (substring text first last))))))
                (should (equal (ns-text-input-substring start len) expected))))))
        (should (equal (ns-text-input-substring 1 most-positive-fixnum)
                       (list 0 units text)))
        (should-not (ns-text-input-substring most-positive-fixnum 1))
        (should-error (ns-text-input-substring -1 2) :type 'wrong-type-argument)
        (with-temp-buffer
          (insert "Unrelated")
          (should (equal (ns-text-input-substring 0 units) (list 0 units text)))))
      (widen)
      (erase-buffer)
      (should-not (ns-text-input-substring 0 1))
      (set-buffer-multibyte nil)
      (insert "abc")
      (should (equal (ns-text-input-substring 1 10) '(1 2 "bc"))))))

(defun core-cocoa-run-input (action)
  "Drive ACTION from AppKit and dispatch the resulting input events."
  (let (result)
    (core-cocoa-input-probe action)
    (with-timeout (5 (ert-fail "AppKit input timeout"))
      (while (not (setq result (core-cocoa-input-probe)))
        (accept-process-output nil 0.02)))
    (should (equal result "ok"))
    (garbage-collect)
    (with-timeout (5 (ert-fail "AppKit dispatch timeout"))
      (while (read-event nil nil 0.03)))))

(ert-deftest core-cocoa-replacements ()
  (save-window-excursion
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (buffer-enable-undo)
      (insert "XA😀旧BY")
      (narrow-to-region 2 6)
      (goto-char (point-max))
      (setq mark-active nil)
      (redisplay t)
      (let ((tick (buffer-chars-modified-tick)))
        (core-cocoa-run-input 'invalid)
        (should (= tick (buffer-chars-modified-tick)))
        (core-cocoa-run-input 'preview)
        (should (overlayp ns-working-overlay))
        (should (equal (overlay-get ns-working-overlay 'display) "中😺文"))
        (should (equal (list (overlay-start ns-working-overlay)
                             (overlay-end ns-working-overlay)) '(3 5)))
        (should (= tick (buffer-chars-modified-tick)))
        (core-cocoa-run-input 'commit)
        (should-not ns-working-overlay)
        (should (equal (buffer-string) "A新文B"))
        (should (= (point) 5))
        (undo-only 1)
        (should (equal (buffer-string) "A😀旧B"))
        (core-cocoa-run-input 'preview)
        (core-cocoa-run-input 'partial)
        (should (equal (buffer-string) "A中新文B"))
        (undo-only 1)
        (should (equal (buffer-string) "A😀旧B"))
        (core-cocoa-run-input 'preview)
        (core-cocoa-run-input 'cancel)
        (should-not ns-working-overlay)
        (should (equal (buffer-string) "A😀旧B"))
        (core-cocoa-run-input 'preview)
        (goto-char (point-max))
        (insert "!")
        (core-cocoa-run-input 'commit)
        (should (equal (buffer-string) "A😀旧B!"))
        (should-not ns-working-overlay)
        (core-cocoa-run-input 'direct)
        (widen)
        (should (equal (buffer-string) "XA新文B!Y"))))))

(ert-deftest core-cocoa-queued-text ()
  (require 'cf-emacs-refactoring)
  (should (cf-emacs-capability-p 'cocoa-replacement))
  (save-window-excursion
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (insert "ABC")
      (let* ((target (vector (selected-window) (current-buffer)
                             (buffer-chars-modified-tick) 1 4 2 3))
             (event (list 'ns-text-edit target "🦋" t)))
        ;; Raw NS key codes and input-event kinds are separate enums.
        (let ((ns-working-text "work"))
          (insert-special-event '(ns-put-working-text))
          (read-event nil nil 0.03)
          (should (overlayp ns-working-overlay))
          (insert-special-event '(ns-unput-working-text))
          (read-event nil nil 0.03)
          (should-not ns-working-overlay))
        ;; Do not apply a queued replacement to another window buffer.
        (insert-special-event event)
        (save-window-excursion
          (with-temp-buffer
            (switch-to-buffer (current-buffer))
            (insert "DEF")
            (read-event nil nil 0.03)
            (should (equal (buffer-string) "DEF"))))
        (should (equal (buffer-string) "ABC"))
        (insert-special-event event)
        (save-restriction
          (narrow-to-region 2 4)
          (read-event nil nil 0.03))
        (should (equal (buffer-string) "ABC"))
        (let ((buffer-read-only t))
          (should-error (ns-text-edit event) :type 'buffer-read-only))
        (insert-special-event event)
        (garbage-collect)
        (read-event nil nil 0.03)
        (should (equal (buffer-string) "A🦋C"))
        (ns-text-edit event)
        (should (equal (buffer-string) "A🦋C"))))))

(ert-deftest core-cocoa-replacement-hooks ()
  (save-window-excursion
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (insert "ABC")
      (let ((event (lambda ()
                     (list 'ns-text-edit
                           (vector (selected-window) (current-buffer)
                                   (buffer-chars-modified-tick) 1 4 2 3)
                           "文😀" t)))
            changes)
        (let ((after-change-functions
               (list (lambda (&rest _) (goto-char 1) (insert "!")))))
          (should-error (ns-text-edit (funcall event))))
        (should (equal (buffer-string) "ABC"))
        (should (= (point) 4))
        (should (eq buffer-undo-list t))
        (buffer-enable-undo)
        (let ((after-change-functions
               (list (lambda (&rest args) (push args changes)))))
          (ns-text-edit (funcall event)))
        (should (equal changes '((2 4 1))))
        (should (= (point) 4))
        (should (equal (buffer-string) "A文😀C"))
        (undo-only 1)
        (should (equal (buffer-string) "ABC"))))))

(ert-deftest core-cocoa-swapped-text ()
  (save-window-excursion
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (insert "x")
      (insert "yz")
      (let ((original (current-buffer)))
        (insert-special-event
         (list 'ns-text-edit (vector (selected-window) original
                                     (buffer-chars-modified-tick) 1 4 2 3)
               "!" t))
        (with-temp-buffer
          (insert "abc")
          (buffer-swap-text original)
          (with-current-buffer original
            (read-event nil nil 0.05)
            (should (equal (buffer-string) "abc"))))))))

(require 'cocoa-metal (expand-file-name "cocoa-metal.el" (file-name-directory load-file-name)))

(defun core-cocoa-repaint-and-exit ()
  "Measure synchronous redisplay in a dedicated Cocoa process."
  (condition-case err
      (progn
        (let ((gc-cons-threshold most-positive-fixnum)
              (inhibit-message t))
          (delete-other-windows)
          (switch-to-buffer (get-buffer-create "*repaint*"))
          (setq-local cursor-type nil mode-line-format nil)
          (dolist (kind '(same unique))
            (erase-buffer)
            (dotimes (i 40)
              (insert (propertize (format "   Menlo %02d Hello World 123456789 ABCDEFGHIJKLMN 0123456789\n"
                                          (if (eq kind 'same) 0 i))
                                  'face '(:family "Menlo" :height 125))))
            (goto-char (point-min))
            (redraw-frame)
            (redisplay t)
            (read-event nil nil 0.1)
            (let ((samples nil) (old (core-metal-replayed (core-cocoa-metal-probe))))
              (dotimes (i 100)
                (let ((start (current-time)))
                  (redraw-frame)
                  (redisplay t)
                  (when (> i 9)
                    (push (* 1000000.0 (float-time (time-since start))) samples))))
              (setq samples (sort samples #'<))
              (let* ((status (core-cocoa-metal-probe))
                     (atlas (equal (getenv "EMACS_COCOA_METAL") "atlas"))
                     (cached (and atlas (not (equal (getenv "EMACS_COCOA_RASTER_CACHE") "0"))))
                     (hits (- (core-metal-replayed status) old)))
                (unless (and status (zerop (core-metal-failed status))
                             (or cached (zerop hits)))
                  (error "Unexpected presenter state %S" status))
                (princ (format "Repaint %s %s p50 %.0f p95 %.0f us replayed %d bytes %d\n"
                               (cond (cached "atlas+cache") (atlas "atlas") (t "copy"))
                               kind (nth 45 samples) (nth 85 samples)
                               hits (core-metal-sample-bytes status))
                       'external-debugging-output)))))
        (kill-emacs 0))
    (error
     (princ (format "Repaint failed: %S\n" err) 'external-debugging-output)
     (kill-emacs 1))))

(defun core-cocoa-drain-atlas (&optional previous)
  (let (status)
    (with-timeout (6 (ert-fail (format "Atlas did not drain %S" status)))
      (while (progn
               (read-event nil nil 0.05)
               (setq status (core-cocoa-metal-probe))
               (should (zerop (core-metal-failed status)))
               (or (> (core-metal-busy status) 0)
                   (> (core-metal-pending status) 0)
                   (and previous (<= (core-metal-offered status)
                                     (core-metal-offered previous)))))))
    status))

(ert-deftest core-cocoa-buffer-rotation ()
  (should (core-cocoa-layer-repair)))

(ert-deftest core-cocoa-clipped-scroll-margin ()
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (setq-local truncate-lines t mode-line-format nil scroll-margin 0
                  scroll-conservatively 8)
      (dotimes (i (* 3 (window-height)))
        (insert (propertize "中" 'face (if (zerop (% i 3)) '(:height 1.6) 'bold))
                (format " e\u0301 %d\n" i)))
      (goto-char 1)
      (let (clipped)
        ;; Vary spacing so a viewport with an exact fit also exercises
        ;; the partially visible bottom row.
        (dolist (gap '(0 1 2 3 4))
          (unless clipped
            (setq-local line-spacing gap)
            (set-window-start nil 1)
            (redisplay t)
            (let ((last (pos-visible-in-window-p t nil t)))
              (when (> (or (nth 3 last) 0) 0)
                (setq clipped (nth 5 last))))))
        (should (and clipped (> clipped 1)))
        (forward-line (1- clipped))
        (should (pos-visible-in-window-p))
        (force-window-update)
        (redisplay t)
        (should (= (window-start) 1))
        (forward-line 1)
        (should-not (pos-visible-in-window-p))
        (should (pos-visible-in-window-p nil nil t))
        (force-window-update)
        (redisplay t)
        (should (> (window-start) 1))
        (should (pos-visible-in-window-p))))))

(ert-deftest core-cocoa-pixel-offset ()
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (setq-local truncate-lines t mode-line-format nil scroll-margin 0)
      (dotimes (i 140)
        (insert (if (zerop (% i 4)) (propertize "大" 'face '(:height 1.35)) "小")
                (format "%04d 中文 日本語 한글 𠀀 👩‍💻\n" i)))
      (let ((start (progn (goto-char 1) (forward-line 40) (point)))
            (project (symbol-function 'internal--pixel-scroll-offset))
            traces within previous repaired)
        (dotimes (pass 2)
          (goto-char start)
          (forward-line 4)
          (set-window-vscroll nil 0 t)
          (set-window-start nil start)
          (redisplay t)
          (should (= 3 (internal--pixel-scroll-offset 3)))
          (should (= -3 (internal--pixel-scroll-offset -3)))
          (should-not (internal--pixel-scroll-offset (window-text-height nil t)))
          (let ((window-scroll-functions (list #'ignore)))
            (should-not (internal--pixel-scroll-offset 1)))
          (save-excursion
            (forward-line 1)
            (should-not (internal--pixel-scroll-offset 1)))
          (let (states)
            (cl-letf (((symbol-function 'internal--pixel-scroll-offset)
                       (lambda (step &optional repair)
                         (when (= pass 1)
                           (let ((offset (funcall project step repair)))
                             (cond ((consp offset) (setq repaired t))
                                   ((numberp offset)
                                    (if (< offset 0) (setq previous t) (setq within t))))
                             offset)))))
              (dolist (delta '(-3 -1 -4 -8 -13 -5 -7 -16 -4 1 4 7 3 8 15 4 12 7 2 -3 -1
                               edge -16 -8 -11 -13 -7 -12 -9 -4 -16 -5 -3 -43))
                ;; Move point close to the bottom to exercise repair on
                ;; variable-height rows and the fallback for a larger jump.
                (when (eq delta 'edge)
                  (goto-char (window-end))
                  (vertical-motion -2)
                  (redisplay t)
                  (setq delta -5))
                (if (< delta 0)
                    (pixel-scroll-precision-scroll-up (- delta))
                  (pixel-scroll-precision-scroll-down delta))
                (redisplay t)
                (push (list (window-start) (window-vscroll nil t) (window-end)
                            (point) (posn-x-y (posn-at-point))
                            (secure-hash 'sha256 (core-cocoa-text-pixels t)))
                      states)))
            (push (nreverse states) traces)))
        (should within)
        (should previous)
        (should repaired)
        (should (equal (car traces) (cadr traces)))
        (save-excursion (insert "changed"))
        (should-not (internal--pixel-scroll-offset 1))))))

(ert-deftest core-cocoa-pixel-row-reuse ()
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (setq-local truncate-lines t mode-line-format nil scroll-margin 0)
      (dotimes (i 140)
        (insert (if (zerop (% i 5)) (propertize "大" 'face '(:height 1.25)) "小")
                (format "%04d 中文 日本語 한글 𠀀 👩‍💻\n" i)))
      (goto-char 1)
      (forward-line 3)
      (set-window-start nil 1)
      (redisplay t)
      (let ((jank-profiler-enabled t))
        (dolist (case '(4 3 -2 -3 deep 2 -2 edit hook overlay numbers))
          (when (eq case 'numbers)
            (remove-overlays)
            (redisplay t))
          (when (eq case 'deep)
            (forward-line 6)
            (redisplay t)
            (setq case 1))
          (let ((window-scroll-functions (and (eq case 'hook) (list #'ignore)))
                (step (if (integerp case) case 1))
                (offset (window-vscroll nil t)))
            (if (< step 0)
                (pixel-scroll-precision-scroll-up (- step))
              (pixel-scroll-precision-scroll-down step))
            (when (eq case 'edit)
              (save-excursion (forward-line 2) (insert "changed ")))
            (when (eq case 'overlay)
              (overlay-put (make-overlay (point) (1+ (point))) 'face 'bold))
            (when (eq case 'numbers) (setq-local display-line-numbers t))
            (jank-profiler-reset)
            (redisplay t)
            (should (eq (integerp case)
                        (and (seq-some (lambda (span)
                                         (assq 'layout-reuse (plist-get span :self-ms)))
                                       (jank-profiler-breakdown 'layout))
                             t)))
            (should (= (+ offset step) (window-vscroll nil t)))
            (should (= 1 (window-start)))
            (let ((pixels (secure-hash 'sha256 (core-cocoa-text-pixels t)))
                  (end (window-end))
                  (cursor (point))
                  (xy (posn-x-y (posn-at-point))))
              (redraw-frame)
              (redisplay t)
              (should (= 1 (window-start)))
              (should (= (+ offset step) (window-vscroll nil t)))
              (should (= cursor (point)))
              (should (= end (window-end)))
              (should (equal xy (posn-x-y (posn-at-point))))
              (should (equal pixels (secure-hash 'sha256 (core-cocoa-text-pixels t)))))))))))

(ert-deftest core-cocoa-forced-row-reuse ()
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (setq-local truncate-lines t mode-line-format nil scroll-margin 0)
      (dotimes (i 140)
        (insert (if (zerop (% i 5)) (propertize "大" 'face '(:height 1.25)) "小")
                (format "%04d 中文 日本語 한글 𠀀 👩‍💻 %d\n" i i)))
      (goto-char 1)
      (set-window-start nil 1)
      (redisplay t)
      (let ((jank-profiler-enabled t))
        (dolist (case '(1 1 3 -3 -1 4 -4 -1 edit hook numbers))
          ;; Compare chains of shifts, including a return to point-min.
          (let ((step (if (integerp case) case 1)))
            (dotimes (_ (if (integerp case) 15 0))
              (should (zerop (forward-line step)))
              (set-window-start nil (point))
              (redisplay t))
            (should (zerop (forward-line step))))
          (let ((target (point))
                (window-scroll-functions (and (eq case 'hook) (list #'ignore))))
            (when (eq case 'numbers) (setq-local display-line-numbers t))
            (set-window-start nil target)
            (when (eq case 'edit)
              (save-excursion (forward-line 1) (insert "changed ")))
            (jank-profiler-reset)
            (redisplay t)
            (let ((flush (jank-profiler-breakdown 'frame-flush)))
              (should (= 1 (length flush)))
              (should (zerop (plist-get (car flush) :missing-ms))))
            ;; Layout can reuse glyphs but must leave pixel copies
            ;; to the frame update.
            (should-not (seq-some (lambda (span)
                                    (assq 'cocoa-scroll (plist-get span :self-ms)))
                                  (jank-profiler-breakdown 'layout)))
            (should (eq (integerp case)
                        (and (seq-some (lambda (span)
                                         (assq 'layout-reuse (plist-get span :self-ms)))
                                       (jank-profiler-breakdown 'layout))
                             t)))
            (should (= target (window-start) (point)))
            (let ((pixels (secure-hash 'sha256 (core-cocoa-text-pixels t)))
                  (thumb (core-cocoa-scroll-thumb))
                  (end (window-end))
                  (xy (posn-x-y (posn-at-point))))
              (redraw-frame)
              (redisplay t)
              (should (= target (window-start) (point)))
              (should (consp thumb))
              (should (equal thumb (core-cocoa-scroll-thumb)))
              (should (= end (window-end)))
              (should (equal xy (posn-x-y (posn-at-point))))
              (should (equal pixels (secure-hash 'sha256 (core-cocoa-text-pixels t)))))))))))

(ert-deftest core-cocoa-metal-scroll-blit ()
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (setq-local truncate-lines t mode-line-format nil)
      (dotimes (i 150)
        (insert (format "%04d 中文 漢字 日本語 line 日本語 %d\n" i i)))
      (goto-char 1)
      (set-window-start nil 1)
      (redisplay t)
      (let ((before (core-cocoa-drain-atlas)) (bytes 0) (full 0))
        (dolist (step '(1 1 1 -1 -1 -1))
          (forward-line step)
          (set-window-start nil (point))
          (let ((offered (core-metal-offered (core-cocoa-metal-probe))))
            (redisplay t)
            ;; Each changed viewport must reach the presenter before
            ;; the next event wait, even when the window is occluded.
            (should (= (1+ offered) (core-metal-offered (core-cocoa-metal-probe))))
            ;; Redraw the same cursor without waiting for a GPU completion.
            ;; The next scroll must still see the latest complete frame.
            (redisplay t)
            (should (= (1+ offered) (core-metal-offered (core-cocoa-metal-probe)))))
          (read-event nil nil 0.02)
          (let* ((old (core-cocoa-metal-probe))
                 (same (core-cocoa-metal-probe 'repeat-clips)))
            (should (= (core-metal-offered old) (core-metal-offered same)))
            (should (= (1+ (core-metal-unchanged old)) (core-metal-unchanged same)))
            (cl-incf bytes (- (core-metal-copied same) (core-metal-copied old)))
            (cl-incf full (- (core-metal-full same) (core-metal-full old)))))
        (princ (format "Metal narrow clip repairs %d of %d bytes\n" bytes full)
               'external-debugging-output)
        (let* ((after (core-cocoa-drain-atlas before))
               (copies (- (core-metal-scroll-copies after) (core-metal-scroll-copies before)))
               (pixels (- (core-metal-scroll-pixels after) (core-metal-scroll-pixels before))))
          (let ((partial (- (core-metal-partial-repeats after)
                            (core-metal-partial-repeats before))))
            (princ (format "Metal scroll %d copies, %d pixels, %d partial repeats\n"
                           copies pixels partial)
                   'external-debugging-output)
            (should (> partial 0)))
          ;; Raw access must resolve all remaining stale tiles.  In
          ;; verification mode this compares every row against the source.
          (let ((raw (core-cocoa-metal-probe 'repeat)))
            (should (= (core-metal-offered after) (core-metal-offered raw)))
            (should (= (core-metal-partial-repeats after) (core-metal-partial-repeats raw)))
            (should (= (1+ (core-metal-unchanged after)) (core-metal-unchanged raw)))
            (should (zerop (core-metal-errors raw))))
          (should (> copies 0))
          (should (> pixels 0))
          (let ((written (- (core-metal-scroll-written after)
                            (core-metal-scroll-written before)))
                (requested (- (core-metal-scroll-requested after)
                              (core-metal-scroll-requested before))))
            (princ (format "Metal CPU scroll %d of %d bytes, %d retained tiles\n"
                           written requested (- (core-metal-retained-tiles after)
                                                (core-metal-retained-tiles before)))
                   'external-debugging-output)
            (should (< 0 written requested)))
          (should (zerop (core-metal-errors after)))
          (when (equal (getenv "EMACS_COCOA_METAL") "verify")
            (should (= (core-metal-checked after) (core-metal-completed after)))))))))

(ert-deftest core-cocoa-metal-scroll-batches ()
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (setq-local truncate-lines t mode-line-format nil)
      (dotimes (i 180)
        (insert (format "%04d 中😀文   repeated line of text\n" i)))
      (goto-char 1)
      (set-window-start nil 1)
      (redisplay t)
      (let ((before (core-cocoa-drain-atlas)))
        ;; Let several redisplays share a writer before draining AppKit.
        (dolist (direction '(1 1 1 -1 -1 -1))
          (dotimes (_ 4)
            (forward-line direction)
            (set-window-start nil (point))
            (redisplay t))
          (core-cocoa-drain-atlas))
        (let* ((after (core-cocoa-drain-atlas before))
               (written (- (core-metal-scroll-written after)
                           (core-metal-scroll-written before)))
               (requested (- (core-metal-scroll-requested after)
                             (core-metal-scroll-requested before))))
          (princ (format "Metal batched scroll %d of %d bytes\n" written requested)
                 'external-debugging-output)
          (should (< 0 written (/ requested 2)))
          ;; Each completed frame needs a writer and at most one
          ;; previous surface, even with several scroll rectangles.
          (let ((frames (- (core-metal-completed after) (core-metal-completed before)))
                (hits (- (core-metal-texture-hits after) (core-metal-texture-hits before)))
                (creates (- (core-metal-texture-creates after)
                            (core-metal-texture-creates before))))
            (should (> hits 0))
            (should (<= frames (+ hits creates) (* 2 frames))))
          (should (zerop (core-metal-errors after)))
          (when (equal (getenv "EMACS_COCOA_METAL") "verify")
            (should (= (core-metal-checked after) (core-metal-completed after)))))))))

(ert-deftest core-cocoa-metal-split-scroll ()
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (setq-local truncate-lines t mode-line-format nil cursor-type nil)
      (dotimes (i 180)
        (insert (format "%04d 中文 split 日本語 %d\n" i i)))
      (let ((left (selected-window)) (right (split-window-right)))
        (cl-labels ((show (offset)
                      (dolist (window (list left right))
                        (goto-char 1)
                        (forward-line (if (eq window left) offset (- 90 offset)))
                        (set-window-start window (point))
                        (set-window-point window (point)))
                      (goto-char (window-start left))
                      (redisplay t)))
          (show 0)
          (let ((before (core-cocoa-drain-atlas)))
            ;; Scroll only the left view.  Keep the right view stationary.
            (dotimes (_ 6)
              (forward-line 1)
              (set-window-start left (point))
              (redisplay t)
              (core-cocoa-drain-atlas))
            (let ((after (core-cocoa-drain-atlas before)))
              (should (> (core-metal-scroll-copies after)
                         (core-metal-scroll-copies before)))
              (should (zerop (core-metal-errors after)))
              (when (equal (getenv "EMACS_COCOA_METAL") "verify")
                (let ((tiles (- (core-metal-compared-tiles after)
                                (core-metal-compared-tiles before)))
                      (bands (- (core-metal-band-tiles after)
                                (core-metal-band-tiles before))))
                  (princ (format "Metal left scroll %d of %d tiles\n" tiles bands)
                         'external-debugging-output)
                  (should (< 0 tiles bands))))))
          (show 0)
          (let ((before (core-cocoa-drain-atlas)))
            (dotimes (i 6)
              (show (1+ i))
              (core-cocoa-drain-atlas))
            (let* ((after (core-cocoa-drain-atlas before))
                   (copies (- (core-metal-scroll-copies after) (core-metal-scroll-copies before)))
                   (pixels (- (core-metal-scroll-pixels after) (core-metal-scroll-pixels before))))
              (princ (format "Metal split scroll %d copies, %d pixels\n" copies pixels)
                     'external-debugging-output)
              (should (> copies 6))
              (should (zerop (core-metal-errors after)))
              (when (equal (getenv "EMACS_COCOA_METAL") "verify")
                (should (= (core-metal-checked after) (core-metal-completed after)))))))))))

(ert-deftest core-cocoa-metal-region ()
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (setq-local cursor-type nil mode-line-format nil transient-mark-mode t)
      (insert (propertize "    Selected text 12345    tail\n"
                          'face '(:family "Menlo" :height 125)))
      (goto-char 2)
      (redraw-frame)
      (redisplay t)
      (let ((plain (core-cocoa-drain-atlas))
            (original (secure-hash 'sha256 (core-cocoa-text-pixels))))
        (push-mark 27 t t)
        (redisplay t)
        (let* ((selected (core-cocoa-drain-atlas plain))
               (extra (- (core-metal-backdrop-pixels selected)
                         (core-metal-backdrop-pixels plain)))
               (highlight (secure-hash 'sha256 (core-cocoa-text-pixels))))
          (princ (format "Metal region %d additional background pixels\n" extra)
                 'external-debugging-output)
          (should (region-active-p))
          (should-not (equal original highlight))
          (should (> extra 0))
          ;; Shrink to three spaces.  No ink remains in the region.
          (set-mark 5)
          (redisplay t)
          (setq selected (core-cocoa-drain-atlas selected))
          (let ((shrunk (secure-hash 'sha256 (core-cocoa-text-pixels))))
            (should-not (equal highlight shrunk))
            (should-not (equal original shrunk))
            ;; The spaces were already highlighted.  Select them again
            ;; from a plain line to exercise an ink-free draw.
            (deactivate-mark)
            (redisplay t)
            (setq plain (core-cocoa-drain-atlas selected))
            (should (equal original (secure-hash 'sha256 (core-cocoa-text-pixels))))
            (push-mark 5 t t)
            (redisplay t)
            (setq selected (core-cocoa-drain-atlas plain))
            (should (equal shrunk (secure-hash 'sha256 (core-cocoa-text-pixels)))))
          (let ((spaces (- (core-metal-backdrop-pixels selected)
                           (core-metal-backdrop-pixels plain))))
            (princ (format "Metal selected spaces %d pixels\n" spaces)
                   'external-debugging-output)
            (should (> spaces 0)))
          (deactivate-mark)
          (redisplay t)
          (let ((restored (core-cocoa-drain-atlas selected)))
            (should (equal original (secure-hash 'sha256 (core-cocoa-text-pixels))))
            (when (equal (getenv "EMACS_COCOA_METAL") "verify")
              (should (= (core-metal-checked restored)
                         (core-metal-completed restored))))))))))

(defun core-cocoa-measure-wave-replay ()
  "Measure forced redraws of long decorated runs in an atlas window."
  ;; The full-height sample includes the echo area.  Clear load messages
  ;; that may contain different build paths before the first redraw.
  (message nil)
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (setq-local cursor-type nil mode-line-format nil truncate-lines t)
      (dotimes (i 16)
        (insert (make-string (% i 4) 32)
                (propertize (make-string 54 32) 'face
                            (if (zerop (% i 2))
                                '(:underline (:style wave :color "red"))
                              '(:background "yellow" :underline (:style wave :color "blue"))))
                "\n"))
      (goto-char 1)
      (redisplay t)
      (let* ((before (core-cocoa-drain-atlas)) (after before) times)
        (dotimes (_ 21)
          (let ((start (current-time)))
            (redraw-frame)
            (redisplay t)
            (push (* 1000 (float-time (time-since start))) times))
          (setq after (core-cocoa-drain-atlas after)))
        (core-metal-report-surface "Wave" before after)
        (princ (format "Wave redraw median %.3f ms, %d GPU decorations\n"
                       (nth 10 (sort times #'<))
                       (- (core-metal-decorations after) (core-metal-decorations before)))
               'external-debugging-output)
        (princ (format "Wave frame fills %d batches %d style slots %d reuses\n"
                       (- (core-metal-fill-batches after) (core-metal-fill-batches before))
                       (- (core-metal-style-slots after) (core-metal-style-slots before))
                       (- (core-metal-style-reuses after) (core-metal-style-reuses before)))
               'external-debugging-output)
        (princ (format "Wave replays %d errors %d pixels %s\n"
                       (- (core-metal-wave-replays after) (core-metal-wave-replays before))
                       (- (core-metal-errors after) (core-metal-errors before))
                       (secure-hash 'sha256 (core-cocoa-text-pixels t)))
               'external-debugging-output)
        (list before after)))))

(ert-deftest core-cocoa-metal-wave-replay ()
  (pcase-let ((`(,before ,after) (core-cocoa-measure-wave-replay)))
    (should (> (core-metal-wave-replays after) (core-metal-wave-replays before)))
    ;; The untouched area below the decorated rows should amortize
    ;; its classification over the repeated frames.
    (let ((filled (- (core-metal-background-pixels after) (core-metal-background-pixels before)))
          (scanned (- (core-metal-background-scans after) (core-metal-background-scans before))))
      (should (> filled scanned)))
    ;; Each frame has several separate decoration and background holes.
    ;; Verify actual editor use in addition to the offscreen shader test.
    (let ((rects (- (core-metal-surface-rects after) (core-metal-surface-rects before)))
          (blits (- (core-metal-surface-blits after) (core-metal-surface-blits before)))
          (draws (- (core-metal-surface-draws after) (core-metal-surface-draws before))))
      (should (> draws 0))
      (should (< (+ draws blits) rects)))
    (should (zerop (core-metal-errors after)))
    (when (equal (getenv "EMACS_COCOA_METAL") "verify")
      (should (= (core-metal-checked after) (core-metal-completed after))))))

(ert-deftest core-cocoa-metal-wave-changes ()
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (setq-local cursor-type nil mode-line-format nil)
      (let (previous original)
        ;; Each transition changes exactly one of the phase, ink or
        ;; underlying pixels.  Return to the initial run at the end.
        (dolist (spec '((4 "red" "white" 32)
                        (5 "red" "white" 32)
                        (5 "blue" "white" 32)
                        (5 "blue" "yellow" 32)
                        (5 "blue" "yellow" ?g)
                        (4 "red" "white" 32)))
          (pcase-let ((`(,offset ,color ,background ,char) spec))
            (erase-buffer)
            (insert (propertize " " 'display `(space :width (,offset)))
                    (propertize (make-string 24 char) 'face
                                `(:background ,background
                                  :underline (:style wave :color ,color)))
                    "\n")
            (goto-char 1)
            (redisplay t)
            (let* ((before (core-cocoa-drain-atlas))
                   (hash (secure-hash 'sha256 (core-cocoa-text-pixels))))
              (should-not (equal previous hash))
              (unless original (setq original hash))
              (setq previous hash)
              (redraw-frame)
              (redisplay t)
              (let ((after (core-cocoa-drain-atlas before)))
                (should (zerop (core-metal-errors after)))
                (should (> (core-metal-wave-replays after)
                           (core-metal-wave-replays before)))
                (should (equal hash (secure-hash 'sha256 (core-cocoa-text-pixels))))))))
        (should (equal previous original))))))

(defun core-cocoa-measure-decorations ()
  "Return verified Metal wave and relief counts for eleven redraws each."
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (setq-local cursor-type nil mode-line-format nil)
      (mapcar
       (lambda (kind)
         (erase-buffer)
         (insert "\n")
         (dolist (face (if (eq kind 'wave)
                           '((:underline (:style wave :color "red"))
                             (:underline (:style wave :color "blue") :background "yellow"))
                         '((:box (:line-width 1 :style released-button) :background "gray70")
                           (:box (:line-width 3 :style pressed-button) :background "gray60"))))
           (insert "   " (propertize (make-string 24 32) 'face face) "\n"))
         (goto-char 1)
         (redisplay t)
         (let* ((before (core-cocoa-drain-atlas))
                (after before) samples)
           (dotimes (_ 11)
             (let ((start (current-time)))
               (redraw-frame)
               (redisplay t)
               (push (* 1000 (float-time (time-since start))) samples))
             (setq after (core-cocoa-drain-atlas after)))
           (let ((draws (- (core-metal-decorations after) (core-metal-decorations before))))
             (princ (format "Metal %s %d decorations, median %.3f ms\n"
                            kind draws (nth 5 (sort samples #'<))) 'external-debugging-output)
             (when (equal (getenv "EMACS_COCOA_METAL") "verify")
               (should (= (core-metal-checked after) (core-metal-completed after))))
             draws)))
       '(wave relief)))))

(ert-deftest core-cocoa-metal-waves-and-relief ()
  (pcase-let ((`(,waves ,edges) (core-cocoa-measure-decorations)))
    (should (>= waves (* 11 2)))
    ;; Four thin sides plus four cleared corners, four outer strokes
    ;; and four inner strips on the thick button.
    (should (>= edges (* 11 16)))))

(ert-deftest core-cocoa-metal-patterns ()
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (setq-local cursor-type 'hollow mode-line-format nil)
      (insert "     \n")
      (dolist (face '((:underline (:style dots :color "black"))
                      (:underline (:style dashes :color "red"))
                      (:box (:line-width 1 :color "blue"))))
        (insert "   " (propertize "                    " 'face face) "\n"))
      (goto-char 2)
      (redisplay t)
      (let ((before (core-cocoa-drain-atlas)) samples after)
        (dotimes (_ 11)
          (let ((start (float-time)))
            (redraw-frame)
            (redisplay t)
            (push (* 1000 (- (float-time) start)) samples))
          (setq after (core-cocoa-drain-atlas (or after before))))
        (let ((lines (- (core-metal-decorations after) (core-metal-decorations before)))
              (edges (- (core-metal-cursors after) (core-metal-cursors before))))
          (princ (format "Metal patterns %d decorations, %d cursor edges, median %.3f ms\n"
                         lines edges (nth 5 (sort samples #'<))) 'external-debugging-output)
          (should (>= lines (* 11 6)))
          (should (>= edges (* 11 4)))
          (when (equal (getenv "EMACS_COCOA_METAL") "verify")
            (should (= (core-metal-checked after) (core-metal-completed after)))))))))

(ert-deftest core-cocoa-metal-solids ()
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (setq-local cursor-type '(bar . 3) mode-line-format nil)
      ;; Measure a change from an empty frame.  Redrawing identical
      ;; pixels can be coalesced and leave only a cursor submission.
      (redisplay t)
      (let ((before (core-cocoa-drain-atlas)))
        (insert "    cursor\n"
                (propertize "            " 'face '(:underline "black" :overline "red"
                                                      :strike-through "blue"))
                "\n" (propertize " " 'display '(space :width 12)
                                  'face '(:background "black")) "\n")
        (goto-char 2)
        (redraw-frame)
        (redisplay t)
        (let* ((after (core-cocoa-drain-atlas before))
               (bg (- (core-metal-backgrounds after) (core-metal-backgrounds before)))
               (lines (- (core-metal-decorations after) (core-metal-decorations before)))
               (bars (- (core-metal-cursors after) (core-metal-cursors before))))
          (princ (format "Metal solids %d backgrounds, %d decorations, %d cursors\n"
                         bg lines bars) 'external-debugging-output)
          (should (> bg 0))
          (should (> lines 0))
          (should (> bars 0))
          (when (equal (getenv "EMACS_COCOA_METAL") "verify")
            (should (= (core-metal-checked after) (core-metal-completed after)))))))))

(ert-deftest core-cocoa-window-atlas ()
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (setq-local cursor-type nil mode-line-format nil)
      (redraw-frame)
      (redisplay t)
      (core-cocoa-drain-atlas)
      (insert (propertize "   Metal glyph atlas 12345\n   Menlo text 56789\n"
                          'face '(:family "Menlo" :height 125
                                  :foreground "black" :background "white")))
      (goto-char 1)
      (let ((before (core-cocoa-metal-probe)) status)
        (redraw-frame)
        (redisplay t)
        (setq status (core-cocoa-drain-atlas before))
        (should (= (core-metal-checked status)
                   (if (equal (getenv "EMACS_COCOA_METAL") "verify")
                       (core-metal-completed status) 0)))
        (let ((runs (- (core-metal-runs status) (core-metal-runs before)))
              (glyphs (- (core-metal-glyphs status) (core-metal-glyphs before))))
          (princ (format "Window atlas %d runs, %d glyphs\n" runs glyphs)
                 'external-debugging-output)
          (should (>= runs 2))
          (should (>= glyphs 45)))
        (let* ((original (secure-hash 'sha256 (core-cocoa-text-pixels)))
               (verified (equal (getenv "EMACS_COCOA_METAL") "verify"))
               (counter (if verified #'core-metal-validated #'core-metal-replayed)))
          (redraw-frame)
          (redisplay t)
          (should (equal original (secure-hash 'sha256 (core-cocoa-text-pixels))))
          (let* ((after (core-cocoa-metal-probe))
                 (delta (- (funcall counter after) (funcall counter status))))
            (princ (format "Text cache %d %s glyphs, %d bytes\n" delta
                           (if verified "validated" "replayed")
                           (core-metal-sample-bytes after))
                   'external-debugging-output)
            (should (zerop (core-metal-errors after)))
            (if (and (not verified) (equal (getenv "EMACS_COCOA_RASTER_CACHE") "0"))
                (progn
                  (should (zerop (core-metal-sample-bytes after)))
                  (should (zerop delta)))
              (should (<= 1 (core-metal-sample-bytes after) (* 8 1024 1024)))
              (should (>= delta 45))))
          (dolist (colors '(("red" "white") ("black" "yellow") ("black" "white")))
            (put-text-property (point-min) (point-max) 'face
                               `(:family "Menlo" :height 125
                                 :foreground ,(car colors) :background ,(cadr colors)))
            (redraw-frame)
            (redisplay t)
            (should (eq (equal original (secure-hash 'sha256 (core-cocoa-text-pixels)))
                        (equal colors '("black" "white")))))
          ;; Move the second run up by exactly one line.  Compare the
          ;; incremental scroll with a repaint, then restore the viewport.
          (goto-char (point-max))
          (insert (make-string 120 ?\n))
          (goto-char (point-min))
          (forward-line 1)
          (set-window-start (selected-window) (point))
          (redisplay t)
          (let ((scrolled (secure-hash 'sha256 (core-cocoa-text-pixels))))
            (should-not (equal scrolled original))
            (redraw-frame)
            (redisplay t)
            (should (equal scrolled (secure-hash 'sha256 (core-cocoa-text-pixels)))))
          (goto-char (point-min))
          (set-window-start (selected-window) (point))
          (redraw-frame)
          (redisplay t)
          (should (equal original (secure-hash 'sha256 (core-cocoa-text-pixels))))
          (should (zerop (core-metal-errors (core-cocoa-metal-probe)))))))))

(ert-deftest core-cocoa-mixed-storage ()
  (require 'cf-emacs-refactoring)
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (setq-local cursor-type nil mode-line-format nil truncate-lines t)
      (dotimes (_ 80) (insert "中😀 text\n"))
      (goto-char 2)
      (jank-profiler-reset)
      (insert (unibyte-string 128 255))
      (goto-char (point-min))
      (set-window-start nil 1)
      (redisplay t)
      (let ((pixels (secure-hash 'sha256 (core-cocoa-text-pixels t))))
        (forward-line 3)
        (set-window-start nil (point))
        (redisplay t)
        (should-not (assq 'rope-materialize (jank-profiler-summary)))
        (internal--materialize-buffer-view)
        (goto-char (point-min))
        (set-window-start nil 1)
        (redraw-frame)
        (redisplay t)
        (should (equal pixels (secure-hash 'sha256 (core-cocoa-text-pixels t))))))))

(ert-deftest core-cocoa-color-atlas ()
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (setq-local cursor-type nil mode-line-format nil)
      (redraw-frame)
      (redisplay t)
      (let ((before (core-cocoa-drain-atlas)))
        (dolist (background '("white" "#203040"))
          (insert "中文 text " (propertize "😀😀 🍎 🌏 👩‍💻" 'face
                                       `(:family "Apple Color Emoji" :height 160
                                         :background ,background))
                  " end\n"))
        (goto-char 1)
        (redraw-frame)
        (redisplay t)
        (let* ((after (core-cocoa-drain-atlas before))
               (count (- (core-metal-color-glyphs after) (core-metal-color-glyphs before))))
          (princ (format "Window atlas %d color glyphs\n" count)
                 'external-debugging-output)
          (should (>= count 10))
          (should (zerop (core-metal-errors after)))
          (when (equal (getenv "EMACS_COCOA_METAL") "verify")
            (should (= (core-metal-checked after) (core-metal-completed after)))))))))

(ert-deftest core-cocoa-metal-composition ()
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (setq-local cursor-type nil mode-line-format nil)
      (redisplay t)
      (core-cocoa-drain-atlas)
      (insert (propertize (apply #'concat (make-list 24 "e\u0301"))
                          'face '(:family "Menlo" :height 125 :background "white" :foreground "red")))
      (goto-char 1)
      (redraw-frame)
      (redisplay t)
      (core-cocoa-drain-atlas)
      ;; Repaint just the composed text after draining the initial frame.
      (put-text-property 1 (point-max) 'face
                         '(:family "Menlo" :height 125 :background "white" :foreground "black"))
      (let ((before (core-cocoa-metal-probe)))
        (force-window-update (selected-window))
        (redisplay t)
        (let ((after (core-cocoa-drain-atlas before)))
          (core-metal-report-glyphs "Composition" before after)
          (should (= (cadr (find-composition 1)) 3))
          (should (zerop (core-metal-errors after)))
          (when (equal (getenv "EMACS_COCOA_METAL") "verify")
            (should (= (core-metal-checked after) (core-metal-completed after))))
          (should (>= (- (core-metal-glyphs after) (core-metal-glyphs before)) 20)))))))

(ert-deftest core-cocoa-mixed-window-atlas ()
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (setq-local cursor-type nil mode-line-format nil)
      (redraw-frame)
      (redisplay t)
      (let ((before (core-cocoa-drain-atlas)))
        (dolist (weight '(normal bold normal))
          (insert (propertize "  Metal 1234  " 'face
                              `(:family "Menlo" :height 125 :weight ,weight
                                :foreground "black" :background "white"))))
        (goto-char 1)
        (redraw-frame)
        (redisplay t)
        (let* ((after (core-cocoa-drain-atlas before))
               (switches (- (core-metal-mixed-switches after)
                            (core-metal-mixed-switches before)))
               (runs (- (core-metal-runs after) (core-metal-runs before))))
          (princ (format "Window atlas mixed %d runs, %d same-line font switches\n"
                         runs switches)
                 'external-debugging-output)
          (should (>= runs 3))
          (should (>= switches 2))
          (should (zerop (core-metal-errors after)))
          (when (equal (getenv "EMACS_COCOA_METAL") "verify")
            (should (= (core-metal-checked after) (core-metal-completed after)))))))))

(defun core-cocoa-measure-burst ()
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (setq-local mode-line-format nil)
      (insert (make-string 100 ?\n))
      (goto-char 1)
      (redisplay t)
      (core-cocoa-drain-atlas)
      (dotimes (i 6)
        (set-frame-size nil (+ 91 i) 32)
        (redisplay t)
        ;; A resize can replace the presenter asynchronously, resetting
        ;; its offer count.  Settle the new surface before the second
        ;; setup offer.  Keep the three measured edits back-to-back.
        (core-cocoa-drain-atlas)
        (insert "中")
        (redisplay t)
        (let ((a (core-cocoa-drain-atlas)))
          (dotimes (_ 3)
            (insert "a")
            (redisplay t))
          (let ((b (core-cocoa-drain-atlas a)))
            (princ (format "Burst %d setup %d coalesced %d submissions %d spare %d cpu %d repair %d errors %d\n"
                           i (core-metal-offered a) (core-metal-coalesced a)
                           (- (core-metal-offered b) (core-metal-offered a))
                           (- (core-metal-spare-uses b) (core-metal-spare-uses a))
                           (- (core-metal-seed-bytes b) (core-metal-seed-bytes a))
                           (- (core-metal-copied b) (core-metal-copied a))
                           (core-metal-errors b))
                   'external-debugging-output)
            (should (>= (core-metal-offered a) 2))
            (should (= 1 (+ (core-metal-spare-ready a) (core-metal-spare-uses a))))
            (should (zerop (core-metal-errors b)))
            (should (= (core-metal-checked b) (core-metal-completed b)))))))))

(ert-deftest core-cocoa-metal-burst ()
  (let ((width (frame-width)) (height (frame-height)))
    (unwind-protect
        (core-cocoa-measure-burst)
      (set-frame-size nil width height)
      (redisplay t)
      (core-cocoa-drain-atlas))))


(ert-deftest core-cocoa-metal-empty-focus ()
  (redisplay t)
  (let ((before (core-cocoa-drain-atlas)))
    ;; Acquiring a tracked context does not imply a write.  Repeat
    ;; across surface rotations and check the independent pixel oracle.
    (dotimes (_ 5)
      (let ((after (core-cocoa-metal-probe 'empty-focus)))
        (should (= (core-metal-offered after) (core-metal-offered before)))
        (should (= (core-metal-unchanged after) (1+ (core-metal-unchanged before))))
        (should (= (core-metal-paint-tiles after) (core-metal-paint-tiles before)))
        (should (= (core-metal-full-paints after) (core-metal-full-paints before)))
        (should (zerop (core-metal-errors after)))
        (setq before after)))
    ;; A raw context can modify any pixel, even with no announced clips.
    (let ((raw (core-cocoa-metal-probe 'repeat)))
      (should (= (core-metal-full-paints raw) (1+ (core-metal-full-paints before))))
      (should (= (core-metal-unchanged raw) (1+ (core-metal-unchanged before))))
      (should (= (core-metal-offered raw) (core-metal-offered before)))
      (should (zerop (core-metal-errors raw))))))

(ert-deftest core-cocoa-metal-local-input ()
  (let ((border (or (frame-parameter nil 'internal-border-width) 0)))
    (unwind-protect
        (dolist (width '(0 6))
          (set-frame-parameter nil 'internal-border-width width)
          (core-cocoa-measure-local-input))
      (set-frame-parameter nil 'internal-border-width border))))

(defun core-cocoa-measure-local-input (&optional input)
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (setq-local mode-line-format nil truncate-lines t)
      (dotimes (i 100)
        (insert (format "%03d  (defun 处理文本 (输入) 日本語 한글 𠀀)\n" i)))
      (goto-char 1)
      (forward-line 5)
      (forward-char 4)
      (let ((start (point)) (keys (or input "a中𠀀한文b")))
        (redisplay t)
        (core-cocoa-drain-atlas)
        (let ((before (core-cocoa-metal-probe)))
          (redisplay t)
          (princ (format "Setup border %d no-op full %d seeded %d used %d offered %d\n"
                         (frame-parameter nil 'internal-border-width)
                         (- (core-metal-full-paints (core-cocoa-drain-atlas))
                            (core-metal-full-paints before))
                         (core-metal-seed-bytes before)
                         (core-metal-spare-uses before)
                         (core-metal-offered before))
                 'external-debugging-output))
        (dotimes (i (length keys))
          (let ((before (core-cocoa-metal-probe)))
            (execute-kbd-macro (vector (aref keys i)))
            (redisplay t)
            (let* ((after (core-cocoa-drain-atlas before))
                   (paint (- (core-metal-paint-tiles after) (core-metal-paint-tiles before)))
                   (change (- (core-metal-changed-tiles after) (core-metal-changed-tiles before)))
                   (area (- (core-metal-surface-tiles after) (core-metal-surface-tiles before)))
                   (full (- (core-metal-full-paints after) (core-metal-full-paints before)))
                   (repairs (- (core-metal-full-repairs after) (core-metal-full-repairs before)))
                   (seed (- (core-metal-seed-bytes after) (core-metal-seed-bytes before))))
              (core-metal-report-surface "Input" before after)
              (princ (format "Input %d clips %d changed %d total %d full %d repairs %d seed %d copied %d spare %d offered %d\n"
                             i paint change area full repairs seed
                             (- (core-metal-copied after) (core-metal-copied before))
                             (core-metal-spare-uses after) (core-metal-offered after))
                     'external-debugging-output)
              (should (zerop (core-metal-errors after)))
              (should (= (core-metal-checked after) (core-metal-completed after)))
              (should (< 0 change))
              (should (<= change paint))
              (should (< paint area))
              (should (zerop full))
              (should (zerop repairs))
              ;; A second submission before completion can need a third
              ;; writer while both earlier surfaces still have readers.
              (when (= 1 (- (core-metal-offered after) (core-metal-offered before)))
                (should (zerop seed)))
              (should (internal--buffer-view-deferred-p)))))
        (should (equal keys (buffer-substring-no-properties start (point))))))))

(ert-deftest core-cocoa-metal-async-flush ()
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (setq-local mode-line-format nil)
      (insert "入力 ")
      (redisplay t)
      (core-cocoa-metal-probe 'scroll-setup)
      (let ((before (core-cocoa-drain-atlas)))
        ;; Alternate a queued key before an offer with a key arriving
        ;; between flushes.  Input must survive either dispatch path.
        (dotimes (i 6)
          (insert "中")
          (when (zerop (% i 2)) (should (core-cocoa-post-key)))
          (redisplay t)
          (when (= 1 (% i 2))
            (should (core-cocoa-post-key))
            (let ((first (core-cocoa-metal-probe)))
              (redisplay t)
              (let ((second (core-cocoa-metal-probe)))
                ;; A second flush needs a distinct submission.
                (should (<= (- (core-metal-async-flushes second)
                               (core-metal-async-flushes first))
                            (- (core-metal-submitted second)
                               (core-metal-submitted first)))))))
          (should (eq (read-event nil nil 2) ?a))
          (core-cocoa-drain-atlas))
        ;; Do not explicitly drain between these submissions.  Ensure
        ;; the normal event loop still delivers every pending key.
        (dotimes (_ 6)
          (should (core-cocoa-post-key))
          (insert "文")
          (redisplay t))
        (dotimes (_ 6) (should (eq (read-event nil nil 2) ?a)))
        (let* ((after (core-cocoa-drain-atlas before))
               (flushes (- (core-metal-async-flushes after)
                           (core-metal-async-flushes before)))
               (frames (- (core-metal-submitted after)
                          (core-metal-submitted before))))
          (princ (format "Metal asynchronous flushes %d of %d, display %S\n"
                         flushes frames (core-cocoa-metal-probe 'display-state))
                 'external-debugging-output)
          (should (<= flushes frames))
          (when (or (= 1 (nth 1 (core-cocoa-metal-probe 'display-state)))
                    (core-cocoa-metal-probe 'keyless))
            (should (> flushes 0)))
          (should (zerop (core-metal-errors after)))
          (should (internal--buffer-view-deferred-p)))))))

(ert-deftest core-cocoa-jank-frame ()
  (require 'cf-emacs-refactoring)
  (save-window-excursion
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (redisplay t)
      (let ((before (core-cocoa-drain-atlas)))
        (jank-profiler-reset)
        (execute-kbd-macro "x")
        (insert "中文 👩‍💻")
        (redisplay t)
        (let ((after (core-cocoa-drain-atlas before)))
          (should (assq 'metal-draw-offer (plist-get (jank-profiler-session) :by-kind)))
          ;; A later AppKit callback must not be required to start rendering.
          (should (seq-some (lambda (call)
                              (assq 'metal-handoff (plist-get call :self-ms)))
                            (jank-profiler-breakdown 'redisplay)))
          (when (= (core-metal-visible after) 1)
            (with-timeout (4 (ert-fail "Missing input to Metal presentation"))
              (while (not (jank-profiler-frame)) (read-event nil nil 0.02)))
            (let* ((frame (jank-profiler-frame))
                   (phases (plist-get frame :self-ms)))
              (should (assq 'command phases))
              (should (assq 'redisplay phases))
              (should (assq 'glyph phases))
              (should (numberp (plist-get frame :submit-ms)))
              (dolist (phase '(metal-queue metal-drawable metal-encode metal-display
                               metal-draw-offer metal-draw-display metal-callback-delay))
                (should (assq phase (plist-get frame :metal-ms))))
              (should (numberp (plist-get frame :display-latency-ms)))
              (should (plist-get (jank-profiler-input-summary) :display-ms))
              (princ (format "Input to display %.3f ms, callback %.3f ms\n"
                             (plist-get frame :display-latency-ms)
                             (plist-get frame :latency-ms))
                     'external-debugging-output))))))))

(defun core-cocoa-drain-burst (serial)
  "Wait for GPU verification and display feedback through SERIAL."
  (let ((status (core-cocoa-drain-atlas)))
    ;; A sleeping screen can hold the most recent drawables until the
    ;; layer reuses them.  Cycle one pool and still require feedback.
    (dotimes (_ 3)
      (when (and (zerop (core-metal-visible status))
                 (< (core-metal-acknowledged status) serial))
        (core-cocoa-metal-probe t)
        (setq status (core-cocoa-drain-atlas))))
    (with-timeout (6 (ert-fail (format "Metal did not drain %d %S" serial status)))
      (while (or (> (core-metal-busy status) 0)
                 (> (core-metal-pending status) 0)
                 (< (core-metal-acknowledged status) serial)
                 (and (= (core-metal-visible status) 1)
                      (< (core-metal-presented status) serial)))
        (read-event nil nil 0.02)
        (setq status (core-cocoa-metal-probe))
        (should (zerop (core-metal-failed status)))))
    (should (= (core-metal-offered status)
               (+ (core-metal-submitted status) (core-metal-coalesced status))))
    (should (= (core-metal-submitted status) (core-metal-completed status)
               (core-metal-checked status)))
    (should (= (core-metal-attached status) 1))
    (should (zerop (core-metal-errors status)))
    status))

(ert-deftest core-cocoa-metal ()
  (require 'cf-emacs-refactoring)
  (unwind-protect
      (let* ((before (core-cocoa-drain-atlas))
             (start (aref (jank-profiler-read) 0))
             (burst (core-cocoa-metal-probe 'pressure))
             final)
        (should burst)
        (let ((scanned (- (core-metal-compared-tiles burst)
                          (core-metal-compared-tiles before)))
              (available (- (core-metal-band-tiles burst)
                            (core-metal-band-tiles before))))
          (princ (format "Metal burst compared %d of %d tiles\n" scanned available)
                 'external-debugging-output)
          (should (< 0 scanned available)))
        (should (zerop (core-metal-failed burst)))
        (should (= (core-metal-busy burst) 1))
        (should (zerop (core-metal-pending burst)))
        (should (= (core-metal-submitted burst) (1+ (core-metal-submitted before))))
        (should (= (core-metal-coalesced burst) (+ 11 (core-metal-coalesced before))))
        (let* ((batch (jank-profiler-read start))
               (kinds (mapcar (lambda (event) (aref event 3)) (aref batch 2))))
          (should (zerop (aref batch 1)))
          (should (= 12 (cl-count 'metal-offer kinds)))
          (should (= (cl-count 'metal-coalesced kinds) 11)))
        (let ((same (core-cocoa-metal-probe 'repeat)))
          (should (= (core-metal-offered same) (core-metal-offered burst)))
          (should (= (core-metal-unchanged same) (1+ (core-metal-unchanged burst)))))
        (setq final (core-cocoa-drain-burst (core-metal-offered burst)))
        (when (zerop (core-metal-presented final))
          (should (zerop (core-metal-visible final)))
          (should (> (core-metal-skipped final) 0)))
        (princ (format "Metal checked=%d coalesced=%d visible=%d presented-serial=%d skipped=%d\n"
                       (core-metal-checked final) (core-metal-coalesced final) (core-metal-visible final)
                       (core-metal-presented final) (core-metal-skipped final))
               'external-debugging-output)
        (should (= 6 (length (core-cocoa-metal-probe 'display-state))))
        ;; A completed command buffer can still be waiting for display
        ;; feedback.  Start a new recording generation so the preceding
        ;; burst cannot publish outcomes without their matching offers.
        (jank-profiler-reset)
        (setq start (aref (jank-profiler-read) 0))
        ;; Detach with work in flight as during a backing resize.
        (core-cocoa-metal-probe t)
        (let ((replacement (core-cocoa-metal-probe 'reset)))
          (should (zerop (core-metal-completed replacement)))
          (should (zerop (core-metal-texture-creates replacement)))
          (should (zerop (core-metal-texture-hits replacement)))
          (should (= (core-metal-offered replacement) 12))
          (should (zerop (core-metal-errors replacement)))
          (should (zerop (core-metal-sample-bytes replacement)))
          (should (>= (core-metal-reused replacement) 8))
          (should (< 0 (core-metal-copied replacement)
                     (/ (core-metal-full replacement) 10)))
          (princ (format "Metal repair %d of %d bytes on %d reuses\n"
                         (core-metal-copied replacement) (core-metal-full replacement)
                         (core-metal-reused replacement))
                 'external-debugging-output))
        (core-cocoa-drain-burst 12)
        (should-not (core-cocoa-metal-probe 'fallback))
        ;; Force a drawable size mismatch and check the CPU fallback.
        (core-cocoa-metal-probe 'mismatch)
        (with-timeout (6 (ert-fail "Missing Metal fallback"))
          (while (zerop (core-metal-failed (core-cocoa-metal-probe)))
            (read-event nil nil 0.02)))
        (should (core-cocoa-metal-probe 'fallback))
        (read-event nil nil 0.05)
        (let* ((batch (jank-profiler-read start))
               (report (jank-profiler-display-summary (aref batch 2))))
          (princ (format "Metal fallback outcomes=%S\n" report) 'external-debugging-output)
          (should (zerop (aref batch 1)))
          (should (> (plist-get report :failed) 0))
          (should (> (plist-get report :abandoned) 0))
          (dolist (key '(:unresolved :duplicates :orphaned))
            (should (zerop (plist-get report key))))))
    (core-cocoa-metal-probe 'reset)
    (redraw-frame)
    (redisplay t)))

(ert-deftest core-cocoa-glyph-phases ()
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (setq-local cursor-type nil)
      ;; The space always snaps to eight pixels.  Only its remainder
      ;; changes the ink origin of the M.  Keep line height constant.
      (insert (propertize " " 'face '(:family "Menlo" :height 133))
              (propertize "M" 'face '(:family "Menlo" :height 199)))
      (goto-char 1)
      (redraw-frame)
      (redisplay t)
      (let ((origin (posn-x-y (posn-at-point 2)))
            (scale (core-cocoa-zoom-probe 'scale))
            (samples (make-hash-table))
            (quarters (make-hash-table)))
        (dolist (height (append (number-sequence 125 140) '(125)))
          (put-text-property 1 2 'face `(:family "Menlo" :height ,height))
          (redisplay t)
          (should (equal origin (posn-x-y (posn-at-point 2))))
          (let* ((space (font-at 1))
                 (advance (core-cocoa-glyph-advance
                           (font-get space :core-text-name)
                           (font-get space :core-text-size) ?\s))
                 (offset (round (* 256 (- advance 8))))
                 (quarter (floor (+ 0.5 (/ (* scale offset) 64.0))))
                 (update (secure-hash 'sha256 (core-cocoa-text-pixels))))
            (redraw-frame)
            (redisplay t)
            (should (equal update (secure-hash 'sha256 (core-cocoa-text-pixels))))
            (when-let* ((old (gethash offset samples)))
              (should (equal old update)))
            (puthash quarter t quarters)
            (puthash offset update samples)))
        (let ((distinct (length (delete-dups (hash-table-values samples)))))
          (should (>= distinct 4))
          ;; Both renderers should distinguish more than four phases
          ;; per backing pixel on a Retina screen.
          (when (= scale 2)
            (should (> distinct (hash-table-count quarters)))))))))

(ert-deftest core-cocoa-fractional-space-width ()
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (setq-local cursor-type nil)
      (dolist (family '("Menlo" "Helvetica"))
        (erase-buffer)
        (insert (propertize (concat "W" (make-string 30 32) "iM")
                            'face (list :family family :height 170)))
        (put-text-property 2 32 'display (list 'space-width (/ 1.0 3)))
        (goto-char 1)
        (redisplay t)
        (let* ((font (font-at 1))
               (name (font-get font :core-text-name))
               (size (font-get font :core-text-size))
               (start (core-cocoa-glyph-advance name size ?W))
               (unit (/ (core-cocoa-glyph-advance name size 32) 3.0))
               (origin (car (posn-x-y (posn-at-point 1)))))
          (dotimes (i 31)
            (let ((xy (posn-x-y (posn-at-point (+ 2 i)))))
              (should (= (car xy) (+ origin (floor (+ start (* i unit) 0.5)))))
              (should (= (posn-point (posn-at-x-y (car xy) (+ 2 (cdr xy)))) (+ 2 i)))))
          (should (= (car (window-text-pixel-size nil 1 33))
                     (floor (+ 0.5 start (* 30 unit)
                               (core-cocoa-glyph-advance name size ?i)))))
          (add-face-text-property 8 15 '(:foreground "red"))
          (redisplay t)
          (let ((pixels (core-cocoa-text-pixels)))
            (setq-local cursor-type 'box)
            (goto-char 12)
            (redisplay t)
            (setq-local cursor-type nil)
            (redisplay t)
            (should (equal pixels (core-cocoa-text-pixels)))
            (redraw-frame)
            (redisplay t)
            (should (equal pixels (core-cocoa-text-pixels)))))))))

(ert-deftest core-cocoa-accent-advance ()
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (setq-local cursor-type nil)
      (let ((composed (make-string 14 ?é))
            (decomposed (apply #'concat (make-list 14 "e\u0301"))))
        (insert (propertize (concat composed "M\n" decomposed "M")
                            'face '(:family "Menlo" :height 125))))
      (goto-char 1)
      (redraw-frame)
      (redisplay t)
      (forward-line 1)
      (let ((start (point)))
        (should (= (cadr (find-composition start)) (+ start 2)))
        (dotimes (i 15)
          (should (= (car (posn-x-y (posn-at-point (1+ i))))
                     (car (posn-x-y (posn-at-point (+ start (* 2 i))))))))
        (should (= (car (window-text-pixel-size nil 1 15))
                   (car (window-text-pixel-size nil start (+ start 28)))))
        (let ((before (secure-hash 'sha256 (core-cocoa-text-pixels))))
          (delete-region start (+ start 28))
          (insert (buffer-substring 1 15))
          (redraw-frame)
          (redisplay t)
          (should (equal before (secure-hash 'sha256 (core-cocoa-text-pixels)))))))))

(ert-deftest core-cocoa-mixed-advances ()
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (setq-local cursor-type nil)
      (insert (propertize "M中é界λ文M中é" 'face '(:family "Menlo" :height 125))
              (propertize "WiWiWi" 'face '(:family "Helvetica" :height 125))
              (propertize "中M" 'face '(:family "Menlo" :height 125)))
      (goto-char 1)
      (redraw-frame)
      (redisplay t)
      (let ((origin (car (posn-x-y (posn-at-point 1))))
            (total 0.0)
            (widths (make-hash-table)))
        (should-not (eq (font-at 1) (font-at 2)))
        (dotimes (i (1- (buffer-size)))
          (let* ((pos (1+ i))
                 (font (font-at pos))
                 (name (font-get font :core-text-name))
                 (size (font-get font :core-text-size))
                 (ch (char-after pos))
                 (advance (core-cocoa-glyph-advance name size ch))
                 (xy (posn-x-y (posn-at-point pos))))
            (ert-info ((format "pos=%d char=%c font=%s size=%s" pos ch name size))
              (should (floatp advance))
              (should (= (car xy) (+ origin (floor (+ 0.5 total)))))
              (should (= (posn-point (posn-at-x-y (1+ (car xy)) (+ 2 (cdr xy))))
                         pos))
              (puthash ch advance widths)
              (cl-incf total advance))))
        (should (> (gethash ?W widths) (gethash ?i widths)))
        (should (= (car (posn-x-y (posn-at-point (1- (point-max)))))
                   (+ origin (floor (+ 0.5 total)))))
        (should (= (car (window-text-pixel-size nil 1 (1- (point-max))))
                   (floor (+ 0.5 total))))
        (add-face-text-property 4 14 '(:foreground "red"))
        (redisplay t)
        (let ((update (secure-hash 'sha256 (core-cocoa-text-pixels))))
          (redraw-frame)
          (redisplay t)
          (should (equal update (secure-hash 'sha256 (core-cocoa-text-pixels)))))))))

(ert-deftest core-cocoa-cell-boundaries ()
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (setq-local cursor-type nil mode-line-format nil transient-mark-mode t)
      (insert (propertize (apply #'concat (make-list 14 "            M\n"))
                          'face '(:family "Menlo" :height 125)))
      (goto-char 1)
      (redraw-frame)
      (redisplay t)
      (let* ((font (font-at 1))
             (height (font-get font :core-text-line-advance))
             (width (font-get font :core-text-advance))
             (scale (core-cocoa-zoom-probe 'scale))
             (edges (window-inside-pixel-edges))
             (x (car edges))
             (y (+ 2.0 (cadr edges)))
             (plain (core-cocoa-text-pixels)))
        (dotimes (i 12)
          (should (= (cdr (posn-x-y (posn-at-point (+ 1 (* i 14)))))
                     (floor (+ 0.5 (* i height))))))
        (dotimes (i 10)
          (let* ((ideal (* (1+ i) width))
                 (cell (+ x (floor (+ 0.5 ideal))))
                 (edge (+ x (/ (floor (+ 0.5 (* scale ideal))) scale))))
            (should (< (core-cocoa-zoom-probe (- edge 0.125) y) cell))
            (should (= (core-cocoa-zoom-probe (+ edge 0.125) y) cell))))
        (push-mark 8 t t)
        (goto-char 2)
        (redisplay t)
        (let ((selected (core-cocoa-text-pixels)))
          (should-not (equal selected plain))
          ;; These spaces contain no ink. Check both physical edges.
          (let* ((stride (* 4 340 (round scale)))
                 (base (* (round (* y scale)) stride))
                 (left (round (* (+ x width) scale)))
                 (right (round (* (+ x (* 7 width)) scale))))
            (cl-loop for col from (1- left) to right
                     for i = (+ base (* 4 col))
                     do (should (eq (equal (substring selected i (+ i 4))
                                           (substring plain i (+ i 4)))
                                    (or (< col left) (>= col right))))))
          (redraw-frame)
          (redisplay t)
          (should (equal selected (core-cocoa-text-pixels))))
        (deactivate-mark)
        (dolist (kind '(box hollow bar hbar))
          (setq-local cursor-type kind)
          (dolist (pos '(2 4 6 8 10))
            (goto-char pos)
            (redisplay t))
          (setq-local cursor-type nil)
          (redisplay t)
          (should (equal (secure-hash 'sha256 plain)
                         (secure-hash 'sha256 (core-cocoa-text-pixels)))))
        (setq-local line-spacing (/ 1.0 (* 3 (frame-char-height))))
        (redisplay t)
        (should (= (cdr (posn-x-y (posn-at-point (+ 1 (* 12 14)))))
                   (+ 4 (floor (+ 0.5 (* 12 height))))))))))

(ert-deftest core-cocoa-cell-advance ()
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (setq-local cursor-type nil tab-width 8)
      (insert (propertize (concat (make-string 41 ?M) "\n1234567\tM\tM\n"
                                  (make-string 41 ?M))
                          'face '(:family "Menlo" :height 125)))
      (goto-char 1)
      (redraw-frame)
      (redisplay t)
      (let* ((advance (font-get (font-at 1) :core-text-advance))
             (origin (car (posn-x-y (posn-at-point 1)))))
        (should (floatp advance))
        (should (/= advance (round advance)))
        (dotimes (i 41)
          (let* ((pos (1+ i))
                 (xy (posn-x-y (posn-at-point pos)))
                 (x (+ origin (floor (+ 0.5 (* i advance))))))
            (should (= (car xy) x))
            (should (= (posn-point (posn-at-x-y (1+ x) (+ 2 (cdr xy)))) pos))))
        (should (= (car (window-text-pixel-size nil 1 41))
                   (floor (+ 0.5 (* 40 advance)))))
        (forward-line 1)
        (dolist (item '((8 . 8) (10 . 16)))
          (should (= (car (posn-x-y (posn-at-point (+ (point) (car item)))))
                     (+ origin (floor (+ 0.5 (* (cdr item) advance)))))))
        (forward-line 1)
        (should (= (car (posn-x-y (posn-at-point (+ (point) 40))))
                   (+ origin (floor (+ 0.5 (* 40 advance))))))
        (add-face-text-property 5 17 '(:foreground "red"))
        (add-face-text-property 18 30 '(:slant italic))
        (redisplay t)
        (should (= (car (posn-x-y (posn-at-point 41)))
                   (+ origin (floor (+ 0.5 (* 40 advance))))))
        (let ((update (secure-hash 'sha256 (core-cocoa-text-pixels))))
          (redraw-frame)
          (redisplay t)
          (should (equal update (secure-hash 'sha256 (core-cocoa-text-pixels))))
          (setq-local cursor-type 'box)
          (dolist (pos '(7 19 23 29 31 39))
            (goto-char pos)
            (redisplay t))
          (should-not (equal update (secure-hash 'sha256 (core-cocoa-text-pixels))))
          (setq-local cursor-type nil)
          (redisplay t)
          (should (equal update (secure-hash 'sha256 (core-cocoa-text-pixels)))))))))

(ert-deftest core-cocoa-supplementary-cascade ()
  (save-window-excursion
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (insert "A" #x20000 #x20bb7 #x20087 #x2a6a5 #x2ffff #x20bb7)
      (internal--buffer-snapshot)
      (dotimes (_ 2)
        (redisplay t)
        (let* ((base (font-at 1))
               (name (font-get base :core-text-name))
               (size (font-get base :core-text-size)))
          (dolist (pos '(2 3 4 5 6 7))
            (let* ((expected (core-cocoa-cascade-glyph name size (char-after pos)))
                   (font (font-at pos))
                   (glyph (and font (aref (font-get-glyphs font pos (1+ pos)) 0))))
              (should (equal expected (and glyph (aref glyph 3))))))
          (should (eq (font-at 3) (font-at 7)))
          (should (internal--buffer-view-deferred-p)))
        (core-cocoa-notify-font-change)
        (clear-font-cache)
        (garbage-collect))
      (when (find-font (font-spec :family "Apple SD Gothic Neo"))
        (goto-char (point-max))
        (insert #xac00 ?한 #xd7a3)
        (redisplay t)
        (dotimes (i 3)
          (let* ((pos (- (point-max) (1+ i)))
                 (font (font-at pos)))
            (should (equal (font-get font :family) (intern "Apple SD Gothic Neo")))
            (should (aref (font-get-glyphs font pos (1+ pos)) 0)))))
      ;; A configured family takes precedence over the native default.
      (when (find-font (font-spec :family "PingFang SC"))
        (unwind-protect
            (progn
              (set-fontset-font "fontset-default" #x20bb7 (font-spec :family "PingFang SC"))
              (clear-font-cache)
              (redisplay t)
              (should (equal (font-get (font-at 3) :family) (intern "PingFang SC"))))
          (set-fontset-font "fontset-default" #x20bb7
                            (font-spec :type 'mac-ct :registry "unicode-sip"))
          (clear-font-cache))))))

(ert-deftest core-cocoa-font-catalog ()
  (skip-unless (fboundp 'core-cocoa-notify-font-change))
  (let* ((scripts '(han kana hangul emoji))
         (query (lambda (script)
                  (mapcar (lambda (font)
                            (mapcar (lambda (key) (font-get font key))
                                    '(:family :weight :width :slant)))
                          (list-fonts (font-spec :script script)))))
         (first (mapcar query scripts)))
    (should (car first))
    (should-not (equal (car first) (car (last first))))
    (core-cocoa-notify-font-change)
    (clear-font-cache)
    (should (equal first (reverse (mapcar query (reverse scripts)))))))

(ert-deftest core-cocoa-default-size ()
  (let ((frame (make-frame '((visibility . nil)))))
    (unwind-protect
        (progn
          (set-face-attribute 'default frame :family "Menlo" :height 125)
          (should (= (face-attribute 'default :height frame) 125))
          (let ((font (face-attribute 'default :font frame)))
            (should (= (font-get font :core-text-size) 12.5))
            (should (= (font-get font :size) 13))))
      (delete-frame frame))))

(ert-deftest core-cocoa-family-override ()
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (setq-local cursor-type nil mode-line-format nil)
      (insert (propertize "M" 'face '(:family "Menlo"))
              (propertize "W" 'face '(:family "Helvetica"))
              (propertize "X" 'face '(:family "Menlo" :weight bold))
              (propertize "Y" 'face '(:family "Menlo" :height 125))
              (propertize "Z" 'face '(:family "Menlo")) "中文")
      (goto-char 1)
      (redisplay t)
      (let ((first (font-at 1))
            (pixels (secure-hash 'sha256 (core-cocoa-text-pixels))))
        (should-not (eq first (font-at 2)))
        (should-not (eq first (font-at 3)))
        (should (= 12.5 (font-get (font-at 4) :core-text-size)))
        (should (eq first (font-at 5)))
        (garbage-collect)
        (should (eq first (font-at 1)))
        ;; A hot family change must not allocate one spec per character.
        (let ((start vector-cells-consed))
          (dotimes (_ 100) (font-at 1) (font-at 2))
          (should (< (- vector-cells-consed start) 100)))
        (clear-face-cache t)
        (garbage-collect)
        (redraw-frame)
        (redisplay t)
        (should (equal pixels (secure-hash 'sha256 (core-cocoa-text-pixels))))
        (should (eq (font-at 1) (font-at 5)))))))

(ert-deftest core-cocoa-font-size ()
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (setq-local cursor-type nil)
      (dolist (height '(120 125 130 125))
        (insert (propertize "M" 'face `(:family "Menlo" :height ,height))))
      (goto-char (point-min))
      (redisplay t)
      (let ((fonts (mapcar #'font-at '(1 2 3 4))))
        (should (equal (mapcar (lambda (font) (font-get font :core-text-size))
                               fonts)
                       '(12.0 12.5 13.0 12.5)))
        (should (eq (nth 1 fonts) (nth 3 fonts)))
        (should-not (eq (nth 1 fonts) (nth 2 fonts))))
      (put-text-property 1 5 'face
                         (list :font (font-spec :family "Menlo" :size 12.5)))
      (redisplay t)
      (should (= (font-get (font-at 1) :core-text-size) 12.5))
      (let (hashes)
        (dolist (height '(120 125 130 125))
          (put-text-property 1 5 'face `(:family "Menlo" :height ,height))
          (redisplay t)
          (let ((update (secure-hash 'sha256 (core-cocoa-text-pixels))))
            (redraw-frame)
            (redisplay t)
            (push (secure-hash 'sha256 (core-cocoa-text-pixels)) hashes)
            (should (equal update (car hashes)))))
        (should (equal (car hashes) (nth 2 hashes)))
        (should (= 3 (length (delete-dups hashes))))))))

(defun core-cocoa-logical-redisplay-and-exit ()
  "Time redisplay of a visible CJK substitution with the gap at EOF."
  (condition-case err
      (let ((gc-cons-threshold most-positive-fixnum)
            (inhibit-message t) samples)
        (delete-other-windows)
        (switch-to-buffer (get-buffer-create "*logical-redisplay*"))
        (setq-local cursor-type nil mode-line-format nil
                    bidi-paragraph-direction 'left-to-right)
        (dotimes (i 200)
          (insert (format "%03d 中文かな한글 abc\n" i)))
        (internal--buffer-snapshot)
        (goto-char 1)
        (forward-line 3)
        (forward-char 4)
        (redisplay t)
        (dotimes (i 220)
          (let ((from (char-after)))
            (subst-char-in-region (point) (1+ (point)) from
                                  (if (= from ?中) ?新 ?中) t))
          (let ((start (current-time)))
            (redisplay t)
            (when (>= i 20)
              (push (* 1e6 (float-time (time-since start))) samples))))
        (unless (and (= (car (internal--buffer-raw-layout)) (point-max)) (= (char-after) ?中))
          (error "Unexpected text or gap movement"))
        (setq samples (sort samples #'<))
        (princ (format "Logical redisplay p50 %.1f p95 %.1f us\n"
                       (nth 99 samples) (nth 189 samples))
               'external-debugging-output)
        (kill-emacs 0))
    (error
     (princ (format "Redisplay failed %S\n" err) 'external-debugging-output)
     (kill-emacs 1))))

(ert-deftest core-cocoa-logical-changes ()
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (setq-local cursor-type nil mode-line-format nil
                  bidi-paragraph-direction 'left-to-right)
      (dotimes (i 200)
        (insert (format "%03d 中文かな한글 abc\n" i)))
      (internal--buffer-snapshot)
      (goto-char 1)
      (forward-line 3)
      (let ((here (+ (point) 4))
            (view (make-indirect-buffer (current-buffer)
                                        (generate-new-buffer-name " *logical*"))))
        (unwind-protect
            (cl-labels ((pixels () (secure-hash 'sha256 (core-cocoa-text-pixels)))
                        (check (old)
                          (redisplay t)
                          (let ((actual (pixels)))
                            (should-not (equal actual old))
                            (redraw-frame)
                            (redisplay t)
                            (should (equal actual (pixels)))
                            actual)))
              (goto-char here)
              (redisplay t)
              (let ((previous (pixels)) (gap (car (internal--buffer-raw-layout))))
                ;; Change the visible line with the gap far offscreen.
                (subst-char-in-region here (1+ here) ?中 ?新)
                (should (= gap (car (internal--buffer-raw-layout))))
                (setq previous (check previous))
                ;; Accumulate disjoint edits across views before painting.
                (with-current-buffer view
                  (goto-char 1)
                  (insert "𠀀")
                  (goto-char (+ here 3))
                  (delete-char 1))
                (setq previous (check previous))
                (goto-char here)
                (insert "改\n")
                (setq previous (check previous))
                (delete-char -2)
                (setq previous (check previous))
                (put-text-property 1 4 'face '(:foreground "red"))
                (setq previous (check previous))
                (let ((ov (make-overlay here (1+ here))))
                  (overlay-put ov 'before-string "注")
                  (setq previous (check previous))
                  (delete-overlay ov)
                  (check previous))))
          (kill-buffer view))))))

(ert-deftest core-cocoa-scene ()
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (setq-local cursor-type nil)
      (insert (propertize "Box A" 'face '(:foreground "#102040" :background "#ddeeff"
                                         :box "red" :underline t))
              (propertize "   " 'display '(space :width 4)
                          'face '(:background "#bbcccc" :box "black" :overline t))
              "e\u0301 中😀\n"
              (propertize "Underline" 'face '(:underline (:style wave :color "blue")))
              (propertize " Old" 'face '(:strike-through t :overline t))
              "\n")
      (goto-char (point-min))
      (redraw-frame)
      (redisplay t)
      (let ((before (core-cocoa-text-pixels)))
        (should (stringp before))
        (put-text-property 2 4 'face '(:foreground "green" :background "black"
                                      :strike-through t :box "blue"))
        (redisplay t)
        (let ((after (core-cocoa-text-pixels)))
          (should (stringp after))
          (redraw-frame)
          (redisplay t)
          (should-not (equal (secure-hash 'sha256 before)
                             (secure-hash 'sha256 after)))
          (should (equal (secure-hash 'sha256 after)
                         (secure-hash 'sha256 (core-cocoa-text-pixels))))
          (princ (format "Cocoa text pixels %s %s\n"
                         (secure-hash 'sha256 before) (secure-hash 'sha256 after))
                 'external-debugging-output))))))

(defun core-cocoa-dispatch-wheel (action)
  "Dispatch one gesture and its native momentum via the active keymap."
  (let ((count 0) event)
    (core-cocoa-input-probe action)
    (with-timeout (3 (ert-fail "Wheel input timeout"))
      (while (not (core-cocoa-input-probe))
        (accept-process-output nil 0.01)))
    (while (setq event (read-event nil nil 0.02))
      (when (and (consp event) (memq (event-basic-type event) '(wheel-down wheel-up)))
        (let ((command (key-binding (vector (event-basic-type event)))))
          (should (eq command 'pixel-scroll-precision))
          (funcall command event)
          (redisplay t)
          (cl-incf count))))
    (should (= count 4))))

(ert-deftest core-cocoa-precision-default ()
  (should pixel-scroll-precision-mode)
  (should-not mwheel-coalesce-scroll-events)
  (save-window-excursion
    (delete-other-windows)
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (setq-local mode-line-format nil)
      (dotimes (i 200) (insert (format "%d 中文 𠀀\n" i)))
      (goto-char 1)
      (forward-line 6)
      (set-window-start nil 1)
      (redisplay t)
      (let* ((anchor (point))
             (y (cdr (posn-x-y (posn-at-point anchor))))
             (steps (1+ (/ (frame-char-height) 4)))
             (distance 0))
        (dolist (action '(wheel wheel-reverse))
          (dotimes (_ steps)
            (core-cocoa-dispatch-wheel action)
            (cl-incf distance (if (eq action 'wheel) 4 -4))
            (should (= (- y (cdr (posn-x-y (posn-at-point anchor)))) distance))))
        (should (= (window-start) 1))
        (should (zerop (window-vscroll nil t)))
        (should (internal--buffer-view-deferred-p))))))

(ert-deftest core-cocoa-precision-tiny-window ()
  (dolist (height '(0 1))
    (cl-letf (((symbol-function 'window-text-height) (lambda (&rest _) height))
              ((symbol-function 'pixel-scroll-precision-scroll-down-page)
               (lambda (_) (ert-fail "No room for a page step"))))
      (pixel-scroll-precision-scroll-down 4))))

(ert-deftest core-cocoa-scroll ()
  (dolist (mode '(lines pixels suppressed))
    (let ((mwheel-coalesce-scroll-events (eq mode 'lines))
          (ns-use-mwheel-momentum (not (eq mode 'suppressed)))
          (ns-scroll-event-delta-factor (if (eq mode 'lines) 1.0 0.5))
          (ns-mwheel-line-height (if (eq mode 'lines) 4 0))
          events event)
      (core-cocoa-input-probe 'wheel)
      (with-timeout (3 (ert-fail "Wheel input timeout"))
        (while (not (core-cocoa-input-probe))
          (accept-process-output nil 0.01)))
      (while (setq event (read-event nil nil 0.05))
        (when (consp event)
          (let ((type (event-basic-type event)))
            (when (memq type '(wheel-up wheel-down wheel-left wheel-right touch-end))
              (push (list type (nth 3 event) (nth 4 event)) events)))))
      (should (equal (nreverse events)
                     (pcase mode
                       ('lines '((wheel-down 1 (0.0 . -4.0))))
                       ('pixels '((wheel-down 0 (0.0 . -1.0))
                                  (wheel-down 0 (0.0 . -1.0))))
                       ('suppressed '((wheel-down 0 (0.0 . -1.0))
                                      (touch-end nil nil)))))))))

(ert-deftest core-cocoa-ax-lines ()
  (save-window-excursion
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (insert "前\n" (apply #'concat (make-list 32768 "文𠀀\n")) "後")
      (internal--buffer-snapshot)
      (narrow-to-region 3 (1- (point-max)))
      (goto-char 40000)
      (redisplay t)
      (let ((jank-profiler-enabled t))
        (jank-profiler-reset)
        (with-temp-buffer (core-cocoa-run-input 'ax-lines))
        (should (internal--buffer-view-deferred-p))
        (should-not (assq 'rope-materialize (jank-profiler-summary)))))))

(ert-deftest core-cocoa-ax-text ()
  (dolist (raw '(nil t))
    (save-window-excursion
      (with-temp-buffer
        (switch-to-buffer (current-buffer))
        (when raw (core-test-use-raw-text))
        (insert "X😀\n中e\u0301\nY")
        (unless raw (internal--buffer-snapshot))
        (goto-char 4)
        (insert ".")
        (delete-char -1)
        (when raw
          (should-not (internal--snapshot-restrict (internal--snapshot-root))))
        (narrow-to-region 2 8)
        (goto-char 5)
        (set-mark 2)
        (setq mark-active t)
        (redisplay t)
        (let ((tick (buffer-chars-modified-tick)))
          (with-temp-buffer
            (insert "Wrong buffer")
            (core-cocoa-run-input 'ax))
          (setq-local text-conversion-style 'password)
          (core-cocoa-run-input 'ax-private)
          (setq-local text-conversion-style nil)
          (setq-local inhibit--record-char t)
          (core-cocoa-run-input 'ax-private)
          (should (= tick (buffer-chars-modified-tick)))
          (should (= (point) 5))
          (should (= (mark) 2)))))))

(ert-deftest core-cocoa-composition ()
  (save-window-excursion
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (insert "A旧B")
      (goto-char 2)
      (set-mark 3)
      (setq mark-active t)
      (redisplay t)
      (let ((tick (buffer-chars-modified-tick)))
        (core-cocoa-run-input 'composition)
        (should (equal (buffer-string) "A旧B"))
        (should (= tick (buffer-chars-modified-tick)))))))

(ert-deftest core-cocoa-private-input ()
  (skip-unless (eq window-system 'ns))
  (let (checked context value)
    (let ((unread-command-events (list ?\r)))
      (minibuffer-with-setup-hook
          (lambda ()
            (insert "ordinary")
            (setq context (ns-text-input-substring 0 100)
                  value (ns-accessibility-text)
                  checked t))
        (read-from-minibuffer "Test prompt ")))
    (should checked)
    (should-not context)
    (should (string-suffix-p "ordinary" value)))
  (let ((unread-command-events (list ?\r))
        password-value)
    (minibuffer-with-setup-hook
        (lambda ()
          (insert "dummy")
          (with-temp-buffer
            (setq password-value (ns-accessibility-text))))
      (read-passwd "Test password "))
    (should (equal password-value "")))
  (save-window-excursion
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (insert "private")
      (setq-local text-conversion-style 'password)
      (should-not (ns-text-input-substring 0 20))
      (should (equal (ns-accessibility-text) "")))))

(ert-deftest core-cocoa-tip-reentry ()
  (skip-unless (eq window-system 'ns))
  (let ((use-system-tooltips nil)
        (cancel (symbol-function 'cancel-timer))
        (calls 0))
    (unwind-protect
        (progn
          (x-show-tip "GC test" nil nil 30)
          (cl-letf (((symbol-function 'cancel-timer)
                     (lambda (timer)
                       (funcall cancel timer)
                       (cl-incf calls)
                       (garbage-collect)
                       (when (= calls 1) (x-hide-tip)))))
            (x-show-tip "GC test" nil nil 30 10 10))
          (should (= calls 1))
          (should-not (x-hide-tip)))
      (x-hide-tip))))

(ert-deftest core-cocoa-delete-popup-frame ()
  (skip-unless (eq window-system 'ns))
  (let* ((frame (make-frame '((visibility . nil))))
         (x-pre-popup-menu-hook
          (list (lambda () (delete-frame frame t) (garbage-collect)))))
    (unwind-protect
        (progn
          (should-not (x-popup-menu (list '(0 0) frame)
                                    '("Title" ("Pane" ("Item" . item)))))
          (should-not (frame-live-p frame)))
      (when (frame-live-p frame) (delete-frame frame t)))))

(ert-deftest core-cocoa-switch-frame ()
  (skip-unless (eq window-system 'ns))
  (let* ((original (selected-frame))
         (frame (make-frame '((visibility . nil) (minibuffer . only))))
         (mru (symbol-function 'get-mru-window))
         (called nil))
    (unwind-protect
        (progn
          (select-frame original)
          (cl-letf (((symbol-function 'get-mru-window)
                     (lambda (&rest args)
                       (setq called t)
                       (garbage-collect)
                       (apply mru args))))
            (select-frame frame))
          (should called)
          (should (eq (selected-frame) frame))
          (should (eq (selected-window) (frame-selected-window frame))))
      (select-frame original)
      (delete-frame frame t))))

;; Cocoa may start in the home directory. Resolve tests from this file.
(defconst core-cocoa-test-directory (file-name-directory load-file-name))

(defun core-check-cocoa-and-exit ()
  "Run the Cocoa checks and terminate the dedicated test process."
  (condition-case err
      (let ((dir core-cocoa-test-directory))
        (unless (and (eq window-system 'ns) (display-graphic-p))
          (error "No graphical Cocoa frame"))
        (load-file (expand-file-name "../src/buffer-tests.el" dir))
        (load-file (expand-file-name "window-roots-tests.el" dir))
        (load-file (expand-file-name "editing-defaults.el" dir))
        (load-file (expand-file-name "snapshot-tests.el" dir))
        (load-file (expand-file-name "cjk-tests.el" dir))
        (load-file (expand-file-name "native-terminal-tests.el" dir))
        (load-file (expand-file-name "newline-tests.el" dir))
        (load-file (expand-file-name "file-async-tests.el" dir))
        (load-file (expand-file-name "file-save-tests.el" dir))
        (load-file (expand-file-name "services-tests.el" dir))
        (load-file (expand-file-name "eglot-review-tests.el" dir))
        (load-file (expand-file-name "../src/xdisp-tests.el" dir))
        (let* ((tests
                (append (when (fboundp 'core-cocoa-input-probe)
                          '(core-cocoa-toolbar-symbols core-cocoa-toolbar
                            core-cocoa-toolbar-rebuild core-cocoa-toolbar-twins core-cocoa-zoom
                            core-cocoa-appearance core-cocoa-composition
                            core-cocoa-replacements core-cocoa-ax-text core-cocoa-ax-lines
                            core-cocoa-font-catalog core-cocoa-supplementary-cascade
                            core-cocoa-default-size core-cocoa-font-size core-cocoa-family-override
                            core-cocoa-cell-advance core-cocoa-cell-boundaries
                            core-cocoa-mixed-advances
                            core-cocoa-fractional-space-width
                            core-cocoa-accent-advance core-cocoa-glyph-phases
                            core-cocoa-logical-changes core-cocoa-scene core-cocoa-scroll
                            core-cocoa-precision-default core-cocoa-precision-tiny-window
                            core-cocoa-file-panel core-cocoa-file-panel-commands))
                        (when (cf-emacs-capability-p 'chez-snapshot)
                          '(cf-chez-backpressure cf-chez-lines cf-chez-lines-bounds
                            cf-chez-stream-lines cf-chez-stream-boundaries
                            cf-chez-stream-output cf-chez-response-buffer))
                        (when (and (fboundp 'internal--treesit-on-ready)
                                   (treesit-language-available-p 'json))
                          '(core-treesit-display-notification core-treesit-display
                            core-treesit-display-auto core-treesit-display-retry
                            core-treesit-display-burst core-treesit-display-interrupted))
                        (when (executable-find "clangd") '(cf-eglot-review-clangd))
                        '(cf-eglot-rename-workspace cf-eglot-rename-rollback cf-eglot-rename-undo
                          cf-review-pages cf-review-pages-check cf-review-long-fields
                          core-save-async-event-loop core-save-async-conflict
                          core-save-async-roundtrip core-save-async-abort
                          core-view-writing-point core-view-indirect-inherits-live-bounds
                          core-view-restriction-undo core-view-transpose-bounds
                          core-marker-chain-lifetime core-marker-undo-reassigned
                          core-marker-relocation core-marker-indirect-undo
                          core-snapshot-deferred-rehydrate
                          core-snapshot-deferred-splice
                          core-snapshot-file-populated-view
                          core-snapshot-deferred-transpose
                          core-snapshot-transpose-indirect-undo
                          core-snapshot-deferred-syntax
                          core-snapshot-deferred-lisp-stream
                          core-snapshot-retained-batch-steps
                          core-snapshot-deferred-batch
                          core-snapshot-deferred-growth
                          core-snapshot-deferred-cjk
                          core-snapshot-swap-versions
                          core-snapshot-swap-partial
                          core-snapshot-swap-unibyte
                          core-snapshot-deferred-compatibility
                          core-snapshot-undo-interior-version
                          core-snapshot-undo-whole-version
                          core-snapshot-undo-batch-origin core-snapshot-undo-batch-hooks
                          core-snapshot-immediate-vector
                          core-snapshot-commit-before-hooks
                          core-snapshot-commit-rejects-before-writing
                          core-snapshot-buffer-initialization
                          core-snapshot-temporary-append
                          core-cjk-charset-translation core-cjk-charset-runs
                          core-cjk-column-widths core-cjk-wrap-defaults
                          core-cjk-column-runs core-cjk-indentation-runs
                          core-cjk-composition-gc core-cjk-long-composition-prefix
                          core-cjk-graphic-prepared-shaper
                          core-cjk-graphic-composition-runs
                          core-cjk-graphic-composition-styles
                          core-cjk-graphic-composition-fragments
                          core-cjk-composition-syntax-progress
                          core-cjk-graphic-composition-alternating
                          core-cjk-graphic-composition-callback-boundary
                          native-terminal-screen native-terminal-copy-and-resume
                          native-terminal-reflow native-terminal-replies
                          native-terminal-scroll-deltas native-terminal-mouse-cells
                          native-terminal-grid native-terminal-direct-rows
                          native-terminal-mouse-pty
                          native-terminal-project-sessions
                          native-terminal-flood-exit
                          native-terminal-local-pty native-terminal-window
                          core-cjk-composition-saves-match-data
                          core-cjk-redisplay-revisions
                          core-newline-absolute-display core-newline-message-spans
                          core-newline-physical-columns
                          core-cjk-visual-breaks core-snapshot-cjk-coordinates
                          core-snapshot-translate-shared core-snapshot-translate-callbacks
                          core-snapshot-translate-sequences core-snapshot-translate-indirect
                          core-snapshot-translate-reentrant-undo core-snapshot-translate-strings
                          core-snapshot-distant-edits
                          core-snapshot-replace-buffer-contents
                          core-snapshot-skip-runs
                          core-snapshot-replace-captures
                          core-snapshot-replace-capture-hooks
                          core-snapshot-replace-capture-fallback
                          core-snapshot-regexp-backreferences
                          core-snapshot-regexp-backtrack
                          core-snapshot-regexp-line-bounds
                          core-snapshot-regexp-posix-loop-end
                          core-snapshot-regexp-syntax-gc
                          core-snapshot-literal-search
                          core-snapshot-search-case-width
                          core-snapshot-compare-ranges
                          core-snapshot-replace-diff-cursors
                          core-snapshot-replace-range-share
                          core-snapshot-replace-range-alias
                          core-snapshot-replace-range-convert
                          core-snapshot-insert-buffer-share
                          core-snapshot-insert-buffer-hooks
                          core-snapshot-compact-indirect
                          core-snapshot-compact-edges
                          core-snapshot-growth-paste
                          core-snapshot-growth-replace
                          core-snapshot-direct-splice core-snapshot-delete-reentrant-undo
                          core-snapshot-encode-in-place core-snapshot-encode-reentrant
                          core-snapshot-encode-destination core-snapshot-encode-killed-source
                          core-snapshot-growth-reentrant-undo
                          core-snapshot-middle-edits
                          core-snapshot-file-direct-small
                          core-snapshot-file-direct-range
                          core-snapshot-file-direct-eof
                          core-snapshot-file-direct-fallback
                          core-snapshot-staged-file-lifetime
                          core-snapshot-file-replace-blocks
                          core-snapshot-file-utf8-boundaries
                          core-snapshot-file-utf8-fragment
                          core-snapshot-file-utf8-translation
                          core-snapshot-file-utf8-fallback
                          core-snapshot-file-replace-decoded
                          core-snapshot-file-growth
                          core-snapshot-utf8-file-input
                          core-snapshot-file-probe
                          core-snapshot-decoded-file
                          core-cocoa-mixed-storage core-snapshot-mixed-storage
                          core-snapshot-mixed-windows
                          core-snapshot-live-ordinary-edits
                          core-snapshot-live-substrings
                          core-snapshot-root-lifetime core-snapshot-indexed-line-motion
                          core-snapshot-indirect-shared-root
                          core-snapshot-sliding-restriction
                          core-snapshot-enclosing-view core-save-async-after-narrowed-read
                          core-snapshot-narrowed-batch core-save-async-after-narrowed-batch
                          core-save-async-backup-copy core-save-async-backup-conflicts
                          core-save-async-backup-versions core-save-async-short-stream
                          core-save-async-cancel-command core-snapshot-stop-stale-pipe
                          core-file-async-event-loop core-file-async-insert
                          core-file-async-cancel core-file-async-visit
                          core-file-async-cancel-selected core-file-async-stop-stale-stream
                          core-save-async-coding core-save-async-coding-roundtrip
                          core-file-async-visit-boundary
                          core-file-async-visit-cached-prefix
                          core-file-async-visit-mixed-prefix
                          core-file-async-panel-visit core-file-async-visit-window
                          core-file-async-visit-replaced-after-exit
                          core-snapshot-direct-fragment core-file-async-rollback
                          core-snapshot-xml-runs
                          core-snapshot-base64-runs
                          core-snapshot-base64-padding
                          core-snapshot-base64-invalid
                          core-snapshot-statistics-gap
                          core-snapshot-statistics-version
                          core-snapshot-statistics-newline-edits
                          core-snapshot-lines core-snapshot-line-edit core-snapshot-utf16
                          core-snapshot-decode-eol core-snapshot-decode-crlf-boundaries
                          core-snapshot-decode-shared core-snapshot-decode-escaped
                          core-snapshot-decode-destination core-snapshot-decode-fallback
                          core-snapshot-detect-leaves core-snapshot-detect-raw-splits
                          core-snapshot-detect-raw-multibyte
                          core-snapshot-process-region core-snapshot-process-reentrant
                          core-snapshot-pipe core-snapshot-pipe-range core-snapshot-pipe-cancel
                          core-cocoa-image-cache
                          core-interactive-defaults
                          core-cocoa-toolbar-local core-cocoa-queued-text
                          core-cocoa-replacement-hooks
                          core-cocoa-swapped-text core-cocoa-input-substrings
                          core-cocoa-deferred-input
                          core-cocoa-private-input
                          core-cocoa-clipped-scroll-margin
                          core-cocoa-text-ranges test-line-spacing
                          xdisp-test-format-mode-line core-window-restore-callback
                          core-cocoa-tip-reentry core-cocoa-delete-popup-frame
                          core-cocoa-switch-frame)
                        (when (and (fboundp 'core-cocoa-layer-repair)
                                   (not (getenv "EMACS_COCOA_METAL")))
                          '(core-cocoa-buffer-rotation core-cocoa-forced-row-reuse
                            core-cocoa-pixel-row-reuse core-cocoa-pixel-offset))
                        (when (and (fboundp 'core-cocoa-metal-probe)
                                   (member (getenv "EMACS_COCOA_METAL") '("atlas" "verify")))
                          '(core-cocoa-window-atlas core-cocoa-mixed-window-atlas
                            core-cocoa-metal-composition
                            core-cocoa-color-atlas
                            core-cocoa-metal-region core-cocoa-metal-solids
                            core-cocoa-metal-wave-changes
                            core-cocoa-metal-wave-replay
                            core-cocoa-metal-waves-and-relief
                            core-cocoa-metal-patterns
                            core-cocoa-forced-row-reuse core-cocoa-pixel-row-reuse
                            core-cocoa-pixel-offset
                            core-cocoa-metal-scroll-blit core-cocoa-metal-split-scroll
                            core-cocoa-metal-scroll-batches core-cocoa-metal-async-flush))
                        (when (equal (getenv "EMACS_COCOA_METAL") "verify")
                          '(core-cocoa-metal-burst core-cocoa-metal-local-input
                            core-cocoa-metal-empty-focus
                            core-cocoa-jank-frame core-cocoa-metal))))
               (stats (ert-run-tests-batch (cons 'member tests))))
          (dolist (name tests)
            (let* ((test (ert-get-test name))
                   (result (ert-test-most-recent-result test)))
              (unless (ert-test-result-expected-p test result)
                (princ (format "%s failed with %S\n" name
                               (if (ert-test-result-with-condition-p result)
                                   (ert-test-result-with-condition-condition result)
                                 result))
                       'external-debugging-output))))
          (princ (format "Cocoa tests: %d expected, %d unexpected, %d skipped\n"
                         (ert-stats-completed-expected stats)
                         (ert-stats-completed-unexpected stats)
                         (ert-stats-skipped stats))
                 'external-debugging-output)
          (kill-emacs (if (= (length tests) (ert-stats-completed-expected stats)) 0 1))))
    (error
     (princ (error-message-string err) 'external-debugging-output)
     (kill-emacs 2))))
