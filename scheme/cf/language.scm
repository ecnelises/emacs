;; SPDX-License-Identifier: GPL-3.0-or-later
;; Explicit local and native SSH LSP connections. Each pair of project root and argv
;; gets a separate stream. No server-supplied commands or settings are executed.
(library (cf language)
  (export make-language-service visit-language-result uri-path)
  (import (chezscheme) (cf tools) (cf json) (cf hooks) (cf files) (cf ssh)
          (cf navigator) (cf recovery) (cf orderless) (cf rpc))

  (define (uri path)
    (let ((b (string->utf8 path)))
      (with-output-to-string
        (lambda ()
          (display "file://")
          (do ((i 0 (+ i 1))) ((= i (bytevector-length b)))
            (let* ((v (bytevector-u8-ref b i)) (c (integer->char v)))
              (if (or (<= 65 v 90) (<= 97 v 122) (<= 48 v 57) (memv c '(#\- #\. #\_ #\~ #\/)))
                  (write-char c) (printf "%~2,'0x" v))))))))
  (define (uri-path s)
    (unless (and (string? s) (prefix? "file:///" s)) (error 'lsp "Expected a local file URI"))
    (let ((b (string->utf8 s)))
      (let-values (((out finish) (open-bytevector-output-port)))
        (let loop ((i 7))
          (cond ((= i (bytevector-length b)) (tool-text (finish)))
                ((= 37 (bytevector-u8-ref b i))
                 (let ((v (and (< (+ i 2) (bytevector-length b))
                               (string->number
                                 (string (integer->char (bytevector-u8-ref b (+ i 1)))
                                         (integer->char (bytevector-u8-ref b (+ i 2)))) 16))))
                   (unless (and (fixnum? v) (<= 1 v 255)) (error 'lsp "Invalid file URI escape"))
                   (put-u8 out v))
                 (loop (+ i 3)))
                (else (put-u8 out (bytevector-u8-ref b i)) (loop (+ i 1))))))))

  (define (visit-language-result op result pick jump path)
    (define (location file range label)
      (let ((at (field range "start")))
        (jump file (field at "line") (field at "character"))
        label))
    (define (hover text)
      (cond ((string? text) text)
            ((and (vector? text) (> (vector-length text) 0)) (hover (vector-ref text 0)))
            (else (or (field text "value") "No hover information"))))
    (case op
      ((diagnostics)
       (let ((items (vector->list result)))
         (if (null? items) "No server diagnostics"
             (let* ((rows (map (lambda (d) (cons (field d "message") d)) items))
                    (d (if (null? (cdr rows)) (cdar rows)
                           (pick "Diagnostics" (orderless-filter rows)))))
               (location path (field d "range") (field d "message"))))))
      ((hover) (hover (field result "contents")))
      ((definition)
       (let ((d (if (vector? result) (and (> (vector-length result) 0) (vector-ref result 0))
                    result)))
         (unless (field d "uri") (error 'lsp "No server definition"))
         (location (uri-path (field d "uri")) (field d "range") "Server definition")))
      (else result)))

  (define-record-type document
    (fields id path uri mode (mutable stamp) (mutable version) (mutable diagnostics)))
  (define-record-type request
    (fields id op doc deliver (mutable answer)))

  ;; Lazily partition the workspace once per revision, rather than doing
  ;; filesystem lookups in every server on every input event. Buffer slots
  ;; can shift when an unrelated document closes, so snapshots use IDs.
  (define (remote-path uri)
    (let-values (((host name) (ssh-endpoint uri))) name))
  (define (server-program mode remote?)
    (or (and remote? (editor-tool 'remote-server mode)) (editor-tool 'server mode)))
  (define (make-sources workspace view remote-directory)
    (define previous #f)
    (define groups (make-hashtable equal-hash equal?))
    (define fresh? #f)
    (define (classify! i)
      (unless (workspace 'untitled? i)
        (let* ((mode (mode-name (workspace 'mode i))) (raw (workspace 'path i))
               (remote (and (native-ssh-path? raw) (remote-directory (workspace 'id i))))
               (args (server-program mode remote)))
          (when args
            (let ((path (guard (c (else #f)) (if remote (remote-path raw) (absolute-path raw)))))
              (when path
                (let*-values (((root recursive?) (if remote (values remote #t) (project-root (path-parent path))))
                              ((key) (cons root args))
                              ((start n) (view 'bounds i))
                              ((files) (hashtable-ref groups key '())))
                  ;; Keep a server warm for temporarily narrowed documents
                  ;; without sending it a partial view.
                  (hashtable-set! groups key
                    (if (and (zero? (view 'scope i)) (<= n 1048576)
                             (or remote (not (file-symbolic-link? path))))
                        (cons (list (workspace 'id i) path mode (view 'stamp i)) files)
                        files)))))))))
    (define (refresh!)
      (let* ((slots (iota (workspace 'count)))
             (current (map (lambda (i) (list (workspace 'id i) (workspace 'path i)
                                              (view 'scope i) (view 'stamp i) (mode-name (workspace 'mode i))
                                              (remote-directory (workspace 'id i)))) slots)))
        (unless (equal? current previous)
          (hashtable-clear! groups)
          (for-each classify! (reverse slots))
          (set! previous current))
        (set! fresh? #t)))
    (values
      (lambda (force?)
        (set! fresh? #f)
        (when force? (set! previous #f) (hashtable-clear! groups)))
      (lambda (key)
        (unless fresh? (refresh!))
        (hashtable-ref groups key #f))))

  ;; One outstanding query per server. Streams, message IDs, version
  ;; counters, diagnostics and timeouts never cross a connection.
  (define (make-peer channel key sources workspace view text)
    (define remote (and (native-ssh-path? (car key)) (car key)))
    (define root (if remote (remote-path remote) (car key)))
    (define argv (cdr key))
    (define stream #f)
    (define docs '())
    (define serial 0)
    (define pending #f)
    (define deadline 0)
    (define last-sync 0)
    (define snapshot #f)
    (define empty-since #f)
    (define repaint? #f)
    (define (next!) (set! serial (+ serial 1)) serial)
    (define (stop!)
      (tool-stop! channel)
      (set! stream #f) (set! docs '()) (set! pending #f) (set! snapshot #f))
    (define (notify method params)
      (stream 'send (json-object "method" method "params" params)))
    (define (find-path path)
      (find (lambda (d) (equal? (document-path d) path)) docs))
    (define (receive! msg)
      (let ((method (field msg "method")) (id (field msg "id")) (params (field msg "params")))
        (cond
          ((and id method)
           (stream 'send (json-object "id" id "error"
                           (json-object "code" -32601 "message" "Client method unavailable"))))
          ((equal? method "textDocument/publishDiagnostics")
           (let* ((path (uri-path (field params "uri"))) (d (find-path path))
                  (v (field params "version")) (items (field params "diagnostics")))
             (when (and d (vector? items) (or (not v) (eqv? v (document-version d))))
               (unless (equal? (document-diagnostics d) items)
                 (set! repaint? #t)
                 (document-diagnostics-set! d items)))))
          ((and id pending (eqv? id (request-id pending)))
           (request-answer-set! pending msg)))))
    (define (ask! op method params doc deliver)
      (let ((id (and method (next!))))
        (set! pending (make-request id op doc deliver #f))
        (set! deadline (+ (milliseconds) (if (and remote (eq? op 'initialize)) 15000 4500)))
        (when id (stream 'send (json-object "id" id "method" method "params" params)))))
    (define (cancel!)
      (when pending
        (when (request-id pending)
          (notify "$/cancelRequest" (json-object "id" (request-id pending))))
        (set! pending #f)))
    (define (connect!)
      ;; Only an explicit connection starts a server. Keep the complete
      ;; authority and root in the session key. Only remote absolute paths
      ;; appear in the language server protocol.
      (if remote
          (let-values (((host dir) (ssh-endpoint remote)))
            (tool-start! channel (current-directory)
              (ssh-command host
                (string-append "unset CDPATH; cd " (ssh-quote dir) " && exec"
                  (apply string-append (map (lambda (s) (string-append " " (ssh-quote s))) argv))))))
          (tool-start! channel root argv))
      (set! stream (make-language-stream channel receive!))
      (ask! 'initialize "initialize"
        (json-object "processId" 'null "rootUri" (uri root)
          "capabilities" (json-object
            "general" (json-object "positionEncodings" '#("utf-16"))
            "workspace" (json-object "workspaceEdit" (json-object "documentChanges" #t))
            "textDocument" (json-object "publishDiagnostics" (json-object "versionSupport" #t))))
        #f #f)
      "Starting language server…")
    (define (synchronize!)
      (define current (sources key))
      (set! last-sync (milliseconds))
      (set! empty-since (and (not current) (or empty-since last-sync)))
      (unless (equal? snapshot current)
        ;; Close first, including paths reopened under a new identity.
        (let ((files (or current '())))
          (set! docs
            (filter
              (lambda (doc)
                (let ((file (assq (document-id doc) files)))
                  (or (and file (equal? (cadr file) (document-path doc))
                           (eq? (caddr file) (document-mode doc)))
                      (begin
                        (notify "textDocument/didClose"
                          (json-object "textDocument" (json-object "uri" (document-uri doc))))
                        #f))))
              docs))
          (for-each
            (lambda (file)
              (let* ((id (car file)) (path (cadr file)) (mode (caddr file))
                     (stamp (cadddr file)) (d (find-path path)))
                (cond
                  ((not d)
                   (let ((doc (make-document id path (uri path) mode stamp (next!) #f)))
                     (set! docs (cons doc docs))
                     (notify "textDocument/didOpen"
                       (json-object "textDocument"
                         (json-object "uri" (document-uri doc)
                           "languageId" (case mode
                                          ((objc) "objective-c") ((objcpp) "objective-cpp")
                                          ((shell) "shellscript") (else (symbol->string mode)))
                           "version" (document-version doc)
                           "text" (text (workspace 'lookup id)))))))
                  ((not (eqv? stamp (document-stamp d)))
                   (document-version-set! d (next!))
                   (document-stamp-set! d stamp)
                   (document-diagnostics-set! d #f)
                   (notify "textDocument/didChange"
                     (json-object "textDocument"
                       (json-object "uri" (document-uri d) "version" (document-version d))
                       "contentChanges" (vector (json-object "text" (text (workspace 'lookup id))))))))))
            files))
        (set! snapshot current)))
    (define (request! op path p new-name deliver)
      (cond
        ((and pending (eq? (request-op pending) 'initialize)) "Language server initializing…")
        (else
         (cancel!)
         (synchronize!)
         (let* ((d (or (find-path path) (error 'lsp "Document unavailable")))
                (line (view 'line-at p))
                (col (- (view 'to-utf16 p) (view 'to-utf16 (vector-ref line 2))))
                (params (json-object "textDocument" (json-object "uri" (document-uri d))
                          "position" (json-object "line" (vector-ref line 0) "character" col))))
           (case op
             ((start) (format "~a ready  ~a documents" (car argv) (length docs)))
             ((diagnostics) (ask! op #f #f d deliver) "Checking diagnostics…")
             (else
              (ask! op (string-append "textDocument/" (symbol->string op))
                    (if new-name (cons (cons "newName" new-name) params) params) d deliver)
              (format "Requesting ~a…" op)))))))
    (define (poll! budget)
      (stream 'poll budget)
      (cond
        ((and pending (> (milliseconds) deadline))
         (if (eq? 'initialize (request-op pending)) (error 'lsp "Language server timed out")
             (begin (cancel!) "Language request timed out")))
        ((and pending (eq? 'initialize (request-op pending)))
         (let ((answer (request-answer pending)))
           (and answer
                (let* ((caps (field (field answer "result") "capabilities"))
                       (encoding (field caps "positionEncoding")))
                  (unless (and (list? caps) (or (not encoding) (equal? encoding "utf-16")))
                    (error 'lsp "Language server failed to initialize in UTF-16"))
                  (set! pending #f)
                  (notify "initialized" '())
                  (synchronize!)
                  (format "~a ready  ~a documents" (car argv) (length docs))))))
        ((and pending (not (equal? snapshot (sources key))))
         (cancel!) "Stale language result discarded")
        (pending
         (let* ((r pending) (answer (request-answer r))
                (diag (and (not (request-id r)) (document-diagnostics (request-doc r)))))
           (and (or answer diag)
                (begin
                  (set! pending #f)
                  ;; Run pickers and edits outside the transport guard.
                  (lambda ()
                    (when (field answer "error") (error 'lsp "Language server rejected request"))
                    ((request-deliver r) (or diag (field answer "result"))))))))
        (else
         (when (>= (- (milliseconds) last-sync) 180) (synchronize!))
         #f)))
    (lambda (op . args)
      (case op
        ((connect) (connect!))
        ((decorations)
         (let ((doc (find (lambda (d) (and (eq? (document-id d) (car args))
                                           (= (document-stamp d) (cadr args)))) docs)))
           (and doc (document-diagnostics doc))))
        ((stop) (stop!))
        ((running?) (and stream (or pending (stream 'busy?))))
        ((pending?) pending)
        ((initializing?) (and pending (eq? 'initialize (request-op pending))))
        ((expired?) (and empty-since (> (- (milliseconds) empty-since) 5000)))
        ((cancel) (cancel!))
        ((version)
         (let ((d (find-path (car args))))
           (and d (document-version d))))
        ((poll) (or (poll! (car args))
                    (and repaint? (begin (set! repaint? #f) 'redisplay))))
        (else (apply request! op args)))))

  (define-record-type session (fields key channel peer))
  (define (make-language-service workspace view text remote-directory)
    (define sessions '())
    (define-values (invalidate! sources) (make-sources workspace view remote-directory))
    (define delivering (make-parameter #f))
    (define (lookup key)
      (find (lambda (s) (equal? key (session-key s))) sessions))
    (define (remove! s)
      ((session-peer s) 'stop)
      (set! sessions (remq s sessions)))
    (define (call! s op . args)
      ;; A bad frame or stalled transport can only kill its own process.
      (guard (c (else (remove! s) (raise c)))
        (apply (session-peer s) op args)))
    (define (start! key)
      ;; Recheck the roots and server rules after a profile change, even
      ;; when the buffers have the same IDs, paths and revision stamps.
      (invalidate! #t)
      (let ((channel (find (lambda (id)
                             (not (exists (lambda (s) (= (session-channel s) id)) sessions)))
                           '(1 2 3 4 5 6 7 8))))
        (unless channel (error 'lsp "Eight servers running. Stop one with C-c l k"))
        (let ((s (make-session key channel (make-peer channel key sources workspace view text))))
          (set! sessions (cons s sessions))
          (call! s 'connect))))
    (define (request! op dir path mode p new-name deliver)
      (define args (server-program mode (native-ssh-path? dir)))
      (define key (cons dir args))
      (define s (lookup key))
      (unless args (error 'lsp "No language server configured"))
      (unless (zero? (view 'scope)) (error 'lsp "Widen before querying the server"))
      (when (> (view 'size) 1048576) (error 'lsp "Buffer too large for language server"))
      (when (and (not (native-ssh-path? dir)) (file-symbolic-link? path))
        (error 'lsp "Open the original source file"))
      (cond
        ((or (not s) (eq? op 'reconnect))
         (unless (memq op '(start reconnect)) (error 'lsp "Use C-c l s to connect this project"))
         (when s (remove! s))
         (start! key))
        (else
         (invalidate! #f)
         (set! sessions (cons s (remq s sessions)))
         (call! s op path p new-name deliver))))
    (define (poll!)
      ;; Share the existing per-turn transport budget. Stop after one UI
      ;; callback so that no picker runs with a superseded workspace view.
      (invalidate! #f)
      (let ((budget (quotient 12 (length sessions))))
        (let loop ((remaining sessions))
          (and (pair? remaining)
               (let* ((s (car remaining)) (result (call! s 'poll budget)))
                 (when ((session-peer s) 'expired?) (remove! s))
                 (cond
                   ((procedure? result)
                    ;; Rename and definition checks must query versions
                    ;; from the same server that returned this result.
                    (lambda () (parameterize ((delivering (session-peer s))) (result))))
                   (result result)
                   (else (loop (cdr remaining)))))))))
    (lambda (op . args)
      (case op
        ((stop)
         (if (null? args) (begin (for-each remove! sessions) (invalidate! #t))
             (let ((s (lookup (cons (car args) (server-program (cadr args) (native-ssh-path? (car args)))))))
               (when s (remove! s))))
         "Language server stopped")
        ((running?) (exists (lambda (s) ((session-peer s) 'running?)) sessions))
        ((cancel)
         ;; C-g cancels the most recent outstanding request. Do not tear
         ;; down other projects that happen to be initializing in parallel.
         (let ((s (find (lambda (s) ((session-peer s) 'pending?)) sessions)))
           (when s
             (if ((session-peer s) 'initializing?) (remove! s)
                 (call! s 'cancel)))))
        ((version) (and (delivering) ((delivering) 'version (car args))))
        ((decorations)
         (exists (lambda (s) (apply (session-peer s) 'decorations args)) sessions))
        ((poll) (and (pair? sessions) (poll!)))
        (else (apply request! op args))))))
