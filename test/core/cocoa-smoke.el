;;; cocoa-smoke.el --- Run in an isolated graphical process -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'ert)
(require 'cl-lib)

(ert-deftest core-cocoa-file-panel ()
  (should (cf-emacs-capability-p 'async-file-panel))
  (dolist (mode '(native cancel delete))
    (let ((frame (make-frame)) results tick)
      (unwind-protect
          (with-selected-frame frame
            (redisplay t)
            (cf-emacs-read-file-panel-async
             (lambda (path) (push path results)) temporary-file-directory)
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
              ('delete (delete-frame frame t)))
            (with-timeout (4 (ert-fail "Sheet did not close"))
              (while (or (null results) (core-cocoa-sheet-probe))
                (accept-process-output nil 0.02)))
            (should-not cf-emacs--panel-timer)
            (should (equal results '(nil))))
        (cf-emacs-cancel-file-panel)
        (when (frame-live-p frame) (delete-frame frame t))))))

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

(ert-deftest core-cocoa-input-substrings ()
  (skip-unless (eq window-system 'ns))
  (save-window-excursion
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (let* ((text "😀中e\u0301😺\0a𝄞")
             (offsets (vconcat (cons 0 (cl-loop with n = 0 for c across text
                                                  collect (cl-incf n (if (> c #xffff) 2 1))))))
             (units (aref offsets (length text))))
        (insert "X" text "Y")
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

(ert-deftest core-cocoa-ax-text ()
  (save-window-excursion
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (insert "X😀\n中e\u0301\nY")
      (goto-char 4)
      (insert ".")
      (delete-char -1)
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
        (should (= (mark) 2))))))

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
        (load-file (expand-file-name "snapshot-tests.el" dir))
        (load-file (expand-file-name "file-async-tests.el" dir))
        (load-file (expand-file-name "file-save-tests.el" dir))
        (load-file (expand-file-name "services-tests.el" dir))
        (load-file (expand-file-name "../src/xdisp-tests.el" dir))
        (let* ((tests
                (append (when (fboundp 'core-cocoa-input-probe)
                          '(core-cocoa-toolbar core-cocoa-zoom
                            core-cocoa-appearance core-cocoa-composition
                            core-cocoa-replacements core-cocoa-ax-text
                            core-cocoa-default-size core-cocoa-font-size
                            core-cocoa-scene core-cocoa-scroll core-cocoa-file-panel))
                        (when (cf-emacs-capability-p 'chez-snapshot)
                          '(cf-chez-backpressure cf-chez-lines cf-chez-lines-bounds))
                        '(core-save-async-event-loop core-save-async-conflict
                          core-save-async-roundtrip core-save-async-abort
                          core-save-async-backup-copy core-save-async-backup-conflicts
                          core-save-async-backup-versions
                          core-file-async-event-loop core-file-async-insert
                          core-file-async-cancel core-file-async-visit
                          core-save-async-coding core-save-async-coding-roundtrip
                          core-file-async-visit-boundary
                          core-file-async-panel-visit core-file-async-visit-window
                          core-file-async-visit-replaced-after-exit
                          core-snapshot-direct-fragment core-file-async-rollback
                          core-snapshot-lines core-snapshot-line-edit
                          core-snapshot-pipe core-snapshot-pipe-range core-snapshot-pipe-cancel
                          core-cocoa-toolbar-local core-cocoa-queued-text
                          core-cocoa-replacement-hooks
                          core-cocoa-swapped-text core-cocoa-input-substrings
                          core-cocoa-private-input
                          core-cocoa-text-ranges test-line-spacing
                          xdisp-test-format-mode-line core-window-restore-callback
                          core-cocoa-tip-reentry core-cocoa-delete-popup-frame
                          core-cocoa-switch-frame)))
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
