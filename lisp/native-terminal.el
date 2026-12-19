;;; native-terminal.el --- Local PTY with a native screen -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; M-x native-terminal starts one local shell.  C-c C-j freezes a
;; searchable copy.  C-c C-k resumes.  C-c C-c sends an interrupt.

;;; Code:

(declare-function project-root "project" (project))
(declare-function internal--vt-size "process.c" (screen cols rows))
(declare-function internal--vt-feed "process.c" (screen bytes))
(declare-function internal--vt-snapshot "process.c" (screen &optional full history))

(declare-function internal--vt-grid-size "xdisp.c" (window))
(defvar native-terminal--grid)
(defvar-local native-terminal--root nil)
(defvar-local native-terminal--screen nil)
(defvar-local native-terminal--owner nil)
(defvar-local native-terminal--direct nil)
(defvar-local native-terminal--cursor-row nil)
(defvar-local native-terminal--size nil)
(defvar-local native-terminal--timer nil)
(defvar-local native-terminal--application nil)
(defvar-local native-terminal--paste nil)
(defvar-local native-terminal--copy nil)
(defvar-local native-terminal--mouse nil)
(defvar-local native-terminal--sgr-mouse nil)

(defconst native-terminal--colors
  [nil "#24272e" "#d74e56" "#42a66c" "#c29132" "#4789da" "#ad66cc" "#259ba7" "#c9ced7"
   "#747e8f" "#ff757d" "#6ad590" "#f8cf69" "#7cb5ff" "#df94f8" "#63dbe6" "#f6f7fa"])

(defun native-terminal--face (style)
  (let ((fg (aref native-terminal--colors (logand style 255)))
        (bg (aref native-terminal--colors (logand (ash style -8) 255))))
    (append (when fg (list :foreground fg))
            (when bg (list :background bg))
            (when (not (zerop (logand style 65536))) '(:weight bold))
            (when (not (zerop (logand style 131072))) '(:underline t))
            (when (not (zerop (logand style 262144))) '(:inverse-video t)))))

(defun native-terminal--shift (lines)
  "Move existing screen lines by signed scroll count LINES."
  (cond
   ((> lines 0)
    (goto-char (point-min))
    (forward-line lines)
    (delete-region (point-min) (point))
    (goto-char (point-max))
    (insert-char ?\n lines))
   ((< lines 0)
    (goto-char (point-max))
    (forward-line (1+ lines))
    (delete-region (1- (point)) (point-max))
    (goto-char (point-min))
    (insert-char ?\n (- lines)))))

(defun native-terminal--cell (position)
  "Convert a text POSITION on the painted screen to one-based PTY coordinates."
  (let* ((window (posn-window position))
         (hit (posn-string position))
         (pt (posn-point position)))
    (when (and (window-live-p window) (eq (window-buffer window) (current-buffer))
               (not (posn-area position)) (integerp pt)
               (<= (point-min) pt) (< pt (point-max))
               (not (eq (char-after pt) ?\n)))
      (save-excursion
        (goto-char pt)
        (let* ((index (if hit (cdr hit) (- pt (line-beginning-position))))
               (cells (if hit (get-text-property index 'native-terminal-cells (car hit))
                        (get-text-property pt 'native-terminal-cells)))
               (dx (car-safe (posn-object-x-y position)))
               (width (car-safe (posn-object-width-height position)))
               (col index))
          (when cells
            (let ((end (aref cells (1+ index))))
              (while (and (> index 0) (= (aref cells index) end))
                (setq index (1- index)))
              (setq col (aref cells index))
              (when (and (= (- end col) 2) dx width (> width 1)
                         (>= (* 2 dx) width))
                (setq col (1+ col)))))
          (cons (1+ col) (line-number-at-pos)))))))

(defun native-terminal--mouse-bytes (code cell release sgr)
  "Encode CODE at CELL as an SGR or legacy mouse report."
  (let ((x (car cell)) (y (cdr cell)))
    (cond
     (sgr (format "\e[<%d;%d;%d%c" code x y (if release ?m ?M)))
     ;; The original protocol has one byte per coordinate.  Do not
     ;; accidentally UTF-8 encode a high column or wrap it to zero.
     ((and (<= x 223) (<= y 223))
      (unibyte-string 27 ?\[ ?M (+ 32 (if release 3 code)) (+ 32 x) (+ 32 y))))))

(defun native-terminal--report (process code cell release sgr)
  (when (and cell (process-live-p process))
    (when-let* ((bytes (native-terminal--mouse-bytes code cell release sgr)))
      (process-send-string process bytes)
      t)))

(defun native-terminal-mouse (event)
  "Forward a mouse EVENT to the requesting terminal, including held drags."
  (interactive "e")
  (let* ((start (event-start event))
         (win (posn-window start))
         (type (event-basic-type event))
         (code (cdr (assq type '((mouse-1 . 0) (mouse-2 . 1) (mouse-3 . 2)
                                 (wheel-up . 64) (mouse-4 . 64)
                                 (wheel-down . 65) (mouse-5 . 65))))))
    (when (and code (window-live-p win))
      (when (< code 3) (select-window win))
      (with-current-buffer (window-buffer win)
        (let ((process (get-buffer-process (current-buffer)))
              (cell (native-terminal--cell start))
              (sgr native-terminal--sgr-mouse))
          (when (and process native-terminal--mouse
                     (native-terminal--report process code cell nil sgr)
                     (< code 3))
            (unwind-protect
                (track-mouse
                  (let (next)
                    (while (mouse-movement-p (setq next (read-event)))
                      (when-let* ((drag (and (eq native-terminal--mouse 1002)
                                             (native-terminal--cell (event-end next)))))
                        (unless (equal drag cell)
                          (when (native-terminal--report process (+ 32 code) drag nil sgr)
                            (setq cell drag)))))
                    (if (eq (event-basic-type next) type)
                        (when-let* ((end (native-terminal--cell (event-end next))))
                          (when (native-terminal--mouse-bytes code end t sgr)
                            (setq cell end)))
                      (push next unread-command-events))))
              (native-terminal--report process code cell t sgr))))))))

(defvar native-terminal--mouse-map
  (let ((map (make-sparse-keymap)))
    (dolist (key '(down-mouse-1 down-mouse-2 down-mouse-3
                   wheel-up wheel-down mouse-4 mouse-5))
      (define-key map (vector key) #'native-terminal-mouse))
    map))

(defvar native-terminal--mouse-bindings
  (list (cons 'native-terminal--mouse native-terminal--mouse-map)))

(defun native-terminal-screen-string ()
  "Return the displayed screen as text, including padding and faces.
In copy mode return the frozen searchable text including history."
  (if (vectorp native-terminal--grid)
      (let ((text (mapconcat #'identity native-terminal--grid "\n")))
        (remove-list-of-text-properties 0 (length text) '(cursor) text)
        text)
    (buffer-string)))

(defun native-terminal--row (state i row)
  "Prepare the owned string for changed ROW at index I in STATE."
  (let ((text (car row)))
    (when-let* ((maps (aref state 11)) (cells (aref maps i)))
      (put-text-property 0 (length text) 'native-terminal-cells cells text))
    (dolist (span (cdr row))
      (put-text-property (nth 0 span) (nth 1 span) 'face
                         (native-terminal--face (nth 2 span)) text))
    text))

(defun native-terminal--publish (state)
  "Publish STATE to redisplay.  Only geometry changes need new anchors."
  (let* ((rows (aref state 0))
         (count (length rows))
         (shift (aref state 8))
         (cursor (aref state 1))
         (next (make-vector count nil)))
    (dotimes (i count)
      (let ((row (aref rows i)))
        (aset next i
              (cond
               (row (native-terminal--row state i row))
               ((eq (+ i shift) native-terminal--cursor-row)
                (let ((text (copy-sequence (aref native-terminal--grid (+ i shift)))))
                  (remove-list-of-text-properties 0 (length text) '(cursor) text)
                  text))
               (t (aref native-terminal--grid (+ i shift)))))))
    ;; The cursor row is always freshly owned.  Never change a string
    ;; retained by an older glyph matrix.
    (let* ((text (aref next cursor))
           (x (min (aref state 2) (1- (length text)))))
      (put-text-property x (1+ x) 'cursor 0 text))
    (unless (and (vectorp native-terminal--grid)
                 (= count (length native-terminal--grid)))
      (erase-buffer)
      (insert (mapconcat #'identity
                         (make-list count (propertize " " 'display 'native-terminal-row))
                         "\n")))
    (setq native-terminal--grid next native-terminal--cursor-row cursor)
    (goto-char (1+ (* cursor 2)))
    (force-window-update (current-buffer))
    (point)))

(defun native-terminal--paint (&optional full)
  (when native-terminal--timer
    (cancel-timer native-terminal--timer)
    (setq native-terminal--timer nil))
  (let* ((state (internal--vt-snapshot native-terminal--screen full native-terminal--copy))
         (rows (aref state 0))
         (inhibit-read-only t)
         (inhibit-modification-hooks t)
         (previous 0)
         (target nil))
    (with-silent-modifications
      (if (and native-terminal--direct (not native-terminal--copy))
          (setq target (native-terminal--publish state))
        (if full (erase-buffer) (native-terminal--shift (aref state 8)))
        (goto-char (point-min))
        (dotimes (i (length rows))
          (let ((row (aref rows i)))
            (when row
              (unless full
                (forward-line (- i previous))
                (setq previous i)
                (delete-region (point) (line-end-position)))
              (let ((text (native-terminal--row state i row)))
                (when (= i (aref state 1))
                  (setq target (+ (point) (aref state 2))))
                (insert text)))
            (when (and full (< (1+ i) (length rows))
                       (not (and (aref state 7) (aref (aref state 7) i))))
              (insert "\n"))))
        (goto-char target)))
    (setq native-terminal--application (aref state 4)
          native-terminal--paste (aref state 5)
          native-terminal--mouse (and (not native-terminal--copy)
                                      (aref state 9)
                                      (get-buffer-process (current-buffer))
                                      (aref state 9))
          native-terminal--sgr-mouse (aref state 10)
          cursor-type (and (or native-terminal--copy (aref state 3)) 'box))
    (unless native-terminal--copy
      (dolist (window (get-buffer-window-list (current-buffer) nil t))
        (set-window-start window (point-min) t)
        (set-window-point window target)))))

(defun native-terminal--flush (buffer)
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (setq native-terminal--timer nil)
      (when (and native-terminal--screen (not native-terminal--copy))
        (native-terminal--paint)))))

(defun native-terminal--filter (process bytes)
  (when (buffer-live-p (process-buffer process))
    (with-current-buffer (process-buffer process)
      (when native-terminal--screen
        (let ((reply (internal--vt-feed native-terminal--screen bytes)))
          (when (and reply (process-live-p process))
            (process-send-string process reply)))
        (unless (or native-terminal--copy native-terminal--timer)
          (setq native-terminal--timer
                (run-at-time 0.01 nil #'native-terminal--flush (current-buffer))))))))

(defun native-terminal--sentinel (process _event)
  (when (and (buffer-live-p (process-buffer process)) (not (process-live-p process)))
    (with-current-buffer (process-buffer process)
      (when native-terminal--screen
        ;; Leave searchable plain buffer text when the PTY stops.
        (let ((rebuild native-terminal--direct))
          (setq native-terminal--direct nil)
          (unless native-terminal--copy
            (setq native-terminal--grid t)
            (native-terminal--paint rebuild)))
        (setq native-terminal--mouse nil
              mode-line-process (format " [%s %d]" (process-status process)
                                        (process-exit-status process)))
        (force-mode-line-update)))))

(defun native-terminal--dimensions (window)
  ;; Reserve the wrap column for frames without a fringe.
  (let ((grid (and (display-graphic-p (window-frame window))
                   (internal--vt-grid-size window))))
    (cons (max 2 (min 512 (1- (or (car grid) (window-body-width window)))))
          (max 1 (min 256 (or (cdr grid) (window-body-height window)))))))

(defun native-terminal--resize (_process windows)
  (when (and native-terminal--screen windows)
    (unless (memq native-terminal--owner windows)
      (setq native-terminal--owner (car windows)))
    (let ((size (native-terminal--dimensions native-terminal--owner)))
      (unless (equal size native-terminal--size)
        (internal--vt-size native-terminal--screen (car size) (cdr size))
        (setq native-terminal--size size)
        (unless native-terminal--copy (native-terminal--paint t)))
      size)))

(defun native-terminal--send (text)
  (let ((process (get-buffer-process (current-buffer))))
    (unless (and process (process-live-p process)) (user-error "Terminal has exited"))
    (process-send-string process (encode-coding-string text 'utf-8-unix))))

(defun native-terminal-send-key ()
  "Send the committed character or terminal key to the foreground job."
  (interactive)
  (when native-terminal--timer (native-terminal--paint))
  (let* ((key last-command-event)
         (arrow (assq key '((up . "A") (down . "B") (right . "C") (left . "D"))))
         (special (assq key '((backspace . "\177") (delete . "\e[3~")
                              (home . "\e[H") (end . "\e[F") (prior . "\e[5~")
                              (next . "\e[6~") (return . "\r") (tab . "\t")
                              (escape . "\e")))))
    (native-terminal--send
     (cond (arrow (concat (if native-terminal--application "\eO" "\e[") (cdr arrow)))
           (special (cdr special))
           ((characterp key) (string key))
           (t (user-error "Unsupported terminal key"))))))

(defun native-terminal-interrupt ()
  "Send C-c to the PTY."
  (interactive)
  (native-terminal--send "\C-c"))

(defun native-terminal-paste ()
  "Send the latest kill as text, honoring bracketed paste mode."
  (interactive)
  (when native-terminal--timer (native-terminal--paint))
  (let ((text (substring-no-properties (current-kill 0 t))))
    (when (string-match-p "\e" text) (user-error "Paste contains escape characters"))
    (when (or native-terminal--paste (not (string-match-p "[\r\n]" text))
              (yes-or-no-p "Send line breaks to the shell? "))
      (native-terminal--send (if native-terminal--paste
                                 (concat "\e[200~" text "\e[201~") text)))))

(defvar-keymap native-terminal-copy-map
  "C-c C-k" #'native-terminal-resume)

(defun native-terminal-copy ()
  "Freeze the screen and recent history for ordinary Emacs search and copy."
  (interactive)
  (setq native-terminal--copy t truncate-lines nil
        native-terminal--grid nil bidi-display-reordering t)
  (use-local-map native-terminal-copy-map)
  (setq mode-name "Terminal Copy")
  (native-terminal--paint t)
  (message "C-c C-k resumes the terminal"))

(defvar native-terminal-mode-map)

(defun native-terminal-resume ()
  "Return to the current live screen."
  (interactive)
  (setq native-terminal--copy nil truncate-lines t
        native-terminal--grid t bidi-display-reordering nil)
  (use-local-map native-terminal-mode-map)
  (setq mode-name "Terminal")
  (native-terminal--paint t))

(defvar native-terminal-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map [remap self-insert-command] #'native-terminal-send-key)
    (dolist (key (append (number-sequence 0 31) '(127 up down left right home end
                                                  prior next delete backspace return tab escape)))
      ;; Keep Emacs prefixes, quit and help available.
      (unless (memq key '(3 7 8 24 27))
        (define-key map (vector key) #'native-terminal-send-key)))
    (define-key map (kbd "C-c C-c") #'native-terminal-interrupt)
    (define-key map (kbd "C-c C-y") #'native-terminal-paste)
    (define-key map (kbd "C-c C-j") #'native-terminal-copy)
    (define-key map (kbd "C-c ESC") #'native-terminal-send-key)
    map))

(define-derived-mode native-terminal-mode fundamental-mode "Terminal"
  "Show a local PTY screen.  Use C-c C-j to enter copy mode."
  (buffer-disable-undo)
  ;; Only override precision scrolling while a child requests tracking.
  (setq-local emulation-mode-map-alists
              (cons 'native-terminal--mouse-bindings emulation-mode-map-alists))
  (setq-local native-terminal--grid t
              bidi-display-reordering nil
              line-spacing nil
              truncate-lines t
              buffer-read-only t
              scroll-margin 0
              show-trailing-whitespace nil
              display-line-numbers nil)
  (add-hook 'kill-buffer-hook
            (lambda () (when native-terminal--timer (cancel-timer native-terminal--timer)))
            nil t))

;;;###autoload
(defun native-terminal (&optional program)
  "Start a local PTY running PROGRAM, defaulting to the user's shell.
With a prefix argument, prompt for the executable."
  (interactive (list (when current-prefix-arg (read-file-name "Program: "))))
  (native-terminal--start program "*Native Terminal*" nil))

;;;###autoload
(defun native-terminal-project (&optional new)
  "Visit the last live native shell for this project, or start one.
With prefix NEW, always start a separate session.  Outside a project
use the current directory.  Respect the user's display rules."
  (interactive "P")
  (when (file-remote-p default-directory) (user-error "Local directories only"))
  (require 'project)
  (let* ((project (project-current nil))
         (default-directory (file-name-as-directory
                             (expand-file-name
                              (if project (project-root project) default-directory)))))
    (when (file-remote-p default-directory) (user-error "Local directories only"))
    (let* ((root (file-truename default-directory))
           (existing (unless new
                       (catch 'found
                         (dolist (buffer (buffer-list))
                           (when (and (equal root (buffer-local-value
                                                   'native-terminal--root buffer))
                                      (get-buffer-process buffer)
                                      (process-live-p (get-buffer-process buffer)))
                             (throw 'found buffer)))))))
      (if existing
          (progn (pop-to-buffer existing) existing)
        (native-terminal--start
         nil (format "*terminal: %s*" (file-name-nondirectory
                                       (directory-file-name default-directory)))
         root)))))

(defun native-terminal--start (program name root)
  (unless (fboundp 'internal--vt-size) (user-error "Requires the CMake editor"))
  (when (file-remote-p default-directory) (user-error "Local directories only"))
  (let ((buffer (generate-new-buffer name))
        (program (or program shell-file-name))
        (process-environment (copy-sequence process-environment)))
    (condition-case err
        (progn
          (if root (pop-to-buffer buffer) (switch-to-buffer buffer))
          (native-terminal-mode)
          (setq native-terminal--root root
                native-terminal--owner (selected-window)
                native-terminal--direct (display-graphic-p)
                native-terminal--size (native-terminal--dimensions native-terminal--owner)
                native-terminal--screen (internal--vt-size nil (car native-terminal--size)
                                                          (cdr native-terminal--size)))
          (native-terminal--paint t)
          (setenv "TERM" "vt100")
          (setenv "TERMINFO" nil)
          (setenv "TERMCAP" nil)
          (setenv "COLORTERM" nil)
          ;; Emacs process PTYs start with echo and ONLCR disabled.
          ;; Restore shell conventions before exec, passing the executable
          ;; as an argument, never interpolating it into shell source.
          (let* ((command (list "/bin/sh" "-c"
                                (format "stty sane echo onlcr rows %d columns %d && exec \"$1\""
                                        (cdr native-terminal--size) (car native-terminal--size))
                                "native-terminal" program))
                 (process (make-process :name "native-terminal" :buffer buffer
                                       :command command :connection-type 'pty
                                       :coding 'no-conversion
                                       :filter #'native-terminal--filter
                                       :sentinel #'native-terminal--sentinel)))
            (unless (process-tty-name process)
              (delete-process process)
              (error "Could not allocate a PTY"))
            (process-put process 'adjust-window-size-function #'native-terminal--resize)
            (set-process-window-size process (cdr native-terminal--size)
                                     (car native-terminal--size)))
          buffer)
      (error (kill-buffer buffer) (signal (car err) (cdr err))))))

(provide 'native-terminal)
;;; native-terminal.el ends here
