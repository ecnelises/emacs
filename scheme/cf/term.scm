;; SPDX-License-Identifier: GPL-3.0-or-later
;; Live PTY terminals as ordinary buffers in the 'term major mode.
;; Char mode forwards ordinary keys straight to the PTY while keeping
;; C-x, C-c and M-x for the editor. Line mode is a normal read-only
;; buffer where C-s, motion, selection and M-w work on scrollback.
(library (cf term)
  (export term-commands term-state? term-state-id term-state-mode term-state-exited?
          open-terminal-buffer! open-inferior-buffer! term-char-mode? term-key->bytes
          term-send! term-paste! term-sync! term-close-buffer!)
  (import (chezscheme) (cf interactive) (cf files) (only (cf terminal) terminal-command)
          (only (cf function-keys) function-key-bytes)
          (only (cf arguments) current-prefix-argument)
          (only (cf recovery) register-auxiliary-close!)
          (only (cf display-state) store!))

  (define-record-type term-state
    (fields id directory kind (mutable mode) (mutable exited?) (mutable cols) (mutable rows)
            (mutable origin)))

  (define (term-char-mode? s)
    (and (term-state? s) (eq? (term-state-mode s) 'char) (not (term-state-exited? s))))

  (define start-id (foreign-procedure "cf_term_start_id" (string int int u8* size_t) unsigned))
  (define resize-id (foreign-procedure "cf_term_resize_id" (unsigned int int) int))
  (define send-id (foreign-procedure "cf_term_send_id" (unsigned u8* size_t) int))
  (define close-id (foreign-procedure "cf_term_close_id" (unsigned) int))
  (define paste-mode-id (foreign-procedure "cf_term_paste_mode_id" (unsigned) int))
  (define pump-all (foreign-procedure "cf_term_pump_all" (u8* size_t u8* size_t u8* u8*) int))
  (define snapshot-raw (foreign-procedure "cf_term_snapshot" (unsigned u8* size_t u8*) size_t))
  (define snapshot-spans (foreign-procedure "cf_term_snapshot_spans" (unsigned u8* size_t) size_t))
  (define max-spans 2048)
  (define spans-buf (make-bytevector (* max-spans 12) 0))

  (define (term-marks id)
    (let ((count (snapshot-spans id spans-buf max-spans)))
      (let loop ((i (- count 1)) (out '()))
        (if (< i 0) out
            (let* ((off (* i 12))
                   (a (bytevector-u32-native-ref spans-buf off))
                   (b (bytevector-u32-native-ref spans-buf (+ off 4)))
                   (face (bytevector-u32-native-ref spans-buf (+ off 8))))
              (loop (- i 1)
                    (if (and (< a b) (positive? face))
                        (cons (vector a b face 'term-ansi 'term-ansi) out)
                        out)))))))

  (define (term-snapshot id)
    (let* ((cap 65536)
           (buf (make-bytevector cap))
           (cur (make-bytevector 4 0))
           (n (snapshot-raw id buf cap cur)))
      (cond
        ((= n 0) (values "" 0))
        ((<= n cap)
         (values (utf8->string (bytevector-truncate! buf n))
                 (bytevector-s32-native-ref cur 0)))
        (else
         (let* ((big (make-bytevector n))
                (m (snapshot-raw id big n cur)))
           (values (utf8->string (bytevector-truncate! big (min n m)))
                   (bytevector-s32-native-ref cur 0)))))))

  (define (term-key->bytes key)
    (cond
      ((string? key) (string->utf8 key))
      ((integer? key) (bytevector key))
      ((and (pair? key) (eq? (car key) 'meta))
       (string->utf8 (string-append "\x1b;" (string (cdr key)))))
      ((pair? key) (string->utf8 (cdr key)))
      (else
       (case key
         ((up) (string->utf8 "\x1b;[A"))
         ((down) (string->utf8 "\x1b;[B"))
         ((right) (string->utf8 "\x1b;[C"))
         ((left) (string->utf8 "\x1b;[D"))
         ((home) (string->utf8 "\x1b;[H"))
         ((end) (string->utf8 "\x1b;[F"))
         ((page-up) (string->utf8 "\x1b;[5~"))
         ((page-down) (string->utf8 "\x1b;[6~"))
         ((delete) (string->utf8 "\x1b;[3~"))
         ((backtab) (string->utf8 "\x1b;[Z"))
         ((return) #vu8(13))
         ((tab) #vu8(9))
         ((backspace) #vu8(127))
         (else (function-key-bytes key))))))

  (define (term-send! s bytes)
    (when (and (term-state? s) (not (term-state-exited? s)) (> (bytevector-length bytes) 0))
      (send-id (term-state-id s) bytes (bytevector-length bytes))))

  (define (term-close-buffer! s)
    (when (and (term-state? s) (not (term-state-exited? s)))
      (term-state-exited?-set! s #t)
      (term-state-mode-set! s 'line)
      (close-id (term-state-id s))))

  (define (buffer-name dir kind)
    (let ((base (path-last (if (string? kind) kind dir))))
      (format "*~a: ~a*" (cond ((pair? kind) (car kind)) ((string? kind) "debugger")
                               (kind "REPL") (else "term"))
              (if (or (not base) (string=? base "")) "/" base))))

  (define (canonical-dir path)
    (let ((p (if (and path (not (ssh-path? path)) (file-directory? path))
                 path
                 (or (getenv "HOME") (current-directory)))))
      (parameterize ((current-directory p)) (current-directory))))

  (define (find-live-term ctx dir kind)
    (find (lambda (j)
            (let ((s (ctx 'auxiliary j)))
              (and (term-state? s) (not (term-state-exited? s))
                   (equal? (term-state-kind s) kind)
                   (equal? (term-state-directory s) dir))))
          (ctx 'buffer-order)))

  (define (state ctx)
    (let ((s (ctx 'auxiliary)))
      (unless (term-state? s) (error 'term "Not in a terminal buffer"))
      s))

  (define keys
    '(("C-c C-j" . term-line-mode)
      ("C-c C-k" . term-char-mode)
      ("C-c C-c" . term-send-interrupt)
      ("C-c C-x" . term-send-ctrl-x)
      ("C-c C-d" . term-send-eof)
      ("C-c C-y" . term-paste)))

  (define (open-term ctx)
    (open-terminal-buffer! ctx (canonical-dir (ctx 'buffer-directory (ctx 'slot))) #f))

  (define (open-terminal-buffer! ctx dir kind)
    (open! ctx dir kind #f #f))

  (define (open-inferior-buffer! ctx dir mode argv input)
    (open! ctx dir (cons mode argv) (ctx 'buffer-id (ctx 'slot)) input))

  (define (switch-to-source ctx)
    (let* ((origin (term-state-origin (state ctx)))
           (slot (and origin (ctx 'lookup-id origin))))
      (unless slot (error 'term "No live source buffer"))
      (ctx 'jump slot #f)
      "Returned to source"))

  (define (open! ctx dir kind origin input)
    (define (activate s message)
      (if origin
          (begin
            (term-state-origin-set! s origin)
            (when input
              (unless (positive? (term-send! s input)) (error 'term "REPL input queue full")))
            "REPL   C-c C-z return to source   C-c C-j line mode   C-x k close")
          message))
    (let* ((unique? (and (current-prefix-argument) #t))
           (existing (and (not unique?) (find-live-term ctx dir kind))))
      (cond
        (existing
         (let ((s (ctx 'auxiliary existing)))
           (ctx 'jump existing #f)
           (activate s "Switched to terminal buffer")))
        (else
         (let*-values (((cols rows) (values 80 24))
                       ((cwd argv) (terminal-command dir kind))
                       ((id) (start-id cwd cols rows argv (bytevector-length argv))))
           (when (zero? id) (error 'term "Cannot open terminal PTY"))
           (let ((s (make-term-state id (string->immutable-string dir) kind 'char #f cols rows origin))
                 (local (if origin (cons '("C-c C-z" . term-switch-to-source) keys) keys)))
             (let-values (((text pt) (term-snapshot id)))
               (parameterize ((auxiliary-directory cwd))
                 (guard (e (else (term-close-buffer! s) (raise e)))
                   (ctx 'make-auxiliary (buffer-name dir kind) text s local #t pt 'term)))
               (ctx 'follow
                 (lambda (fresh)
                   (store! (fresh 'buffer-id (fresh 'slot)) (fresh 'stamp) (fresh 'view 'scope)
                           (term-marks id) '())
                   (activate s "Term char mode   C-c C-j line mode   C-x k close"))))))))))

  (define (line-mode ctx)
    (let ((s (state ctx)))
      (term-state-mode-set! s 'line)
      "Term line mode (read-only)   C-c C-k char mode"))

  (define (char-mode ctx)
    (let ((s (state ctx)))
      (when (term-state-exited? s) (error 'term "Terminal process exited"))
      (term-state-mode-set! s 'char)
      (let-values (((text pt) (term-snapshot (term-state-id s))))
        (ctx 'refresh-output s text pt)
        (store! (ctx 'buffer-id (ctx 'slot)) (ctx 'stamp) (ctx 'view 'scope)
                (term-marks (term-state-id s)) '()))
      "Term char mode   C-c C-j line mode"))

  (define (send-byte b)
    (lambda (ctx)
      (let ((s (state ctx)))
        (when (term-state-exited? s) (error 'term "Terminal process exited"))
        (term-send! s (bytevector b))
        "")))

  (define (term-paste! s text)
    (when (term-state-exited? s) (error 'term "Terminal process exited"))
    (when (and (string? text) (positive? (string-length text)))
      (let ((wrapped (if (positive? (paste-mode-id (term-state-id s)))
                         (string-append "\x1b;[200~" text "\x1b;[201~")
                         text)))
        (term-send! s (string->utf8 wrapped))))
    "")

  (define (paste ctx) (term-paste! (state ctx) (ctx 'current-kill)))

  (define (find-slot-by-id workspace id)
    (let ((n (workspace 'count)))
      (let loop ((i 0))
        (cond ((= i n) #f)
              ((let ((s (workspace 'auxiliary i)))
                 (and (term-state? s) (= (term-state-id s) id))) i)
              (else (loop (+ i 1)))))))

  (define changed-buf (make-bytevector (* 64 4) 0))
  (define exited-buf (make-bytevector (* 64 4) 0))
  (define changed-count (make-bytevector 8 0))
  (define exited-count (make-bytevector 8 0))

  ;; Resize visible term panes to match their window size, pump all
  ;; managed PTYs, and push snapshots to their buffers (focused or not).
  ;; Returns #f if nothing changed, #t to redraw, or a message string.
  (define (term-sync! workspace view resize-query)
    (let ((n (workspace 'count)))
      (do ((i 0 (+ i 1))) ((= i n))
        (let ((s (workspace 'auxiliary i)))
          (when (and (term-state? s) (not (term-state-exited? s)))
            (let-values (((cols rows) (resize-query i)))
              (when (and cols rows
                         (or (not (= cols (term-state-cols s)))
                             (not (= rows (term-state-rows s)))))
                (when (positive? (resize-id (term-state-id s) cols rows))
                  (term-state-cols-set! s cols)
                  (term-state-rows-set! s rows))))))))
    (if (zero? (pump-all changed-buf 64 exited-buf 64 changed-count exited-count))
        #f
        (let ((nc (bytevector-u64-native-ref changed-count 0))
              (ne (bytevector-u64-native-ref exited-count 0))
              (dirty? #f)
              (exited-msg #f))
          (do ((k 0 (+ k 1))) ((= k nc))
            (let* ((id (bytevector-u32-native-ref changed-buf (* k 4)))
                   (slot (find-slot-by-id workspace id)))
              (when slot
                (let ((s (workspace 'auxiliary slot)))
                  (when (and (term-state? s) (not (term-state-exited? s)))
                    (let-values (((text pt) (term-snapshot id)))
                      (let ((target (if (eq? (term-state-mode s) 'line)
                                        (min (view 'point slot) (string-length text))
                                        pt)))
                        (view 'replace-output-slot slot text target)
                        (workspace 'mark-auxiliary-saved slot)
                        (store! (workspace 'id slot) (view 'stamp slot) (view 'scope slot)
                                (term-marks id) '())
                        (set! dirty? #t))))))))
          (do ((k 0 (+ k 1))) ((= k ne))
            (let* ((id (bytevector-u32-native-ref exited-buf (* k 4)))
                   (slot (find-slot-by-id workspace id)))
              (when slot
                (let ((s (workspace 'auxiliary slot)))
                  (when (term-state? s)
                    (let-values (((text pt) (term-snapshot id)))
                      (let ((final (string-append text "\n[Process exited]")))
                        (view 'replace-output-slot slot final (string-length final))
                        (workspace 'mark-auxiliary-saved slot)
                        (store! (workspace 'id slot) (view 'stamp slot) (view 'scope slot)
                                (term-marks id) '())))
                    (term-close-buffer! s)
                    (set! exited-msg "Terminal process exited")
                    (set! dirty? #t))))))
          (or exited-msg dirty?))))

  (define (term-commands)
    (define (cmd name doc proc) (session-command name doc '#() proc))
    (list
      (cmd "term" "Open an interactive terminal buffer." open-term)
      (cmd "ansi-term" "Open an interactive terminal buffer." open-term)
      (cmd "vterm" "Open an interactive terminal buffer." open-term)
      (cmd "term-switch-to-source" "Switch back to the source buffer of this REPL." switch-to-source)
      (cmd "term-line-mode" "Switch terminal buffer to read-only line mode." line-mode)
      (cmd "term-char-mode" "Switch terminal buffer to interactive char mode." char-mode)
      (cmd "term-send-interrupt" "Send Ctrl-C to the terminal process." (send-byte 3))
      (cmd "term-send-ctrl-x" "Send Ctrl-X to the terminal process." (send-byte 24))
      (cmd "term-send-eof" "Send Ctrl-D to the terminal process." (send-byte 4))
      (cmd "term-paste" "Paste kill ring text into the terminal." paste)))

  (register-auxiliary-close! (lambda (s) (when (term-state? s) (term-close-buffer! s)))))
