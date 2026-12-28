;; SPDX-License-Identifier: GPL-3.0-or-later
;; Explicit local and native SSH LSP connections. Each pair of project root and argv
;; gets a separate stream. No server-supplied commands or settings are executed.
(library (cf language)
  (export make-language-service)
  (import (chezscheme) (cf tools) (cf json) (cf hooks) (cf files) (cf ssh)
          (only (cf runtime) project-server-program runtime-ref) (cf navigator) (cf recovery) (cf lsp-protocol) (cf lsp-render) (cf rpc))

  (define-record-type document
    (fields id path uri mode (mutable stamp) (mutable version) (mutable diagnostics) (mutable layers)))
  (define-record-type request
    (fields id op doc deliver (mutable answer)))

  ;; Lazily partition the workspace once per revision, rather than doing
  ;; filesystem lookups in every server on every input event. Buffer slots
  ;; can shift when an unrelated document closes, so snapshots use IDs.
  (define (remote-path uri)
    (let-values (((host name) (ssh-endpoint uri))) name))
  (define (make-sources workspace view remote-directory connected?)
    (define previous #f)
    (define groups (make-hashtable equal-hash equal?))
    (define fresh? #f)
    (define (classify! i)
      (unless (workspace 'untitled? i)
        (let* ((mode (mode-name (workspace 'mode i))) (raw (workspace 'path i))
               (remote (and (native-ssh-path? raw) (remote-directory (workspace 'id i)))))
          ;; Check declarations without forcing optional PATH searches.
          ;; Only choose programs under a root with an active connection.
          (when (and (or remote (not (ssh-path? raw)))
                     (or (editor-server-candidates mode)
                         (editor-tool 'server mode)
                         (and remote (editor-tool 'remote-server mode))
                         (exists (lambda (rule)
                                   (and (eq? mode (cadar rule)) (eq? (caddar rule) 'eglot-server-program)))
                                 (runtime-ref 'project-defaults))))
            (let ((path (guard (c (else #f)) (if remote (remote-path raw) (absolute-path raw)))))
              (when path
                (let*-values (((root recursive?) (if remote (values remote #t) (project-root (path-parent path))))
                              ((key) (and (connected? root) (cons root (project-server-program root mode))))
                              ((start n) (view 'bounds i))
                              ((files) (hashtable-ref groups key '())))
                  ;; Keep a server warm for temporarily narrowed documents
                  ;; without sending it a partial view.
                  (when (and key (cdr key))
                    (hashtable-set! groups key
                      (if (and (zero? (view 'scope i)) (<= n 1048576)
                               (or remote (not (file-symbolic-link? path))))
                          (cons (list (workspace 'id i) path mode (view 'stamp i)) files)
                          files))))))))))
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
    (define capabilities '())
    ;; Retain method names and numeric request IDs only. Never keep
    ;; arguments, document contents, or reply bodies in the event list.
    (define events '())
    (define (record! direction id method)
      (let ((s (if (and (string? method) (<= (string-length method) 128)
                        (for-all (lambda (c) (or (char-alphabetic? c) (char-numeric? c)
                                                  (memv c '(#\$ #\/ #\- #\. #\_)))) (string->list method)))
                   method "unknown")))
        (set! events (cons (format "~a  ~a  ~a" direction (if (fixnum? id) id "-") s) events))
        (when (> (length events) 160) (set-cdr! (list-tail events 159) '()))))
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
      (record! "->" #f method)
      (stream 'send (json-object "method" method "params" params)))
    (define (find-path path)
      (find (lambda (d) (equal? (document-path d) path)) docs))
    (define (receive! msg)
      (let ((method (field msg "method")) (id (field msg "id")) (params (field msg "params")))
        (record! "<-" id (or method (if (field msg "error") "error" "reply")))
        (cond
          ((and id method)
           (stream 'send (json-object "id" id "error"
                           (json-object "code" -32601 "message" "Client method unavailable"))))
          ((equal? method "textDocument/publishDiagnostics")
           (let* ((path (uri-path (field params "uri") remote)) (d (find-path path))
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
        (when id
          (record! "->" id method)
          (stream 'send (json-object "id" id "method" method "params" params)))))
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
        (json-object "processId" 'null "rootUri" (uri root remote)
          "capabilities" (client-capabilities))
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
                   (let ((doc (make-document id path (uri path remote) mode stamp (next!) #f '())))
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
                   ;; A momentary hint expires on the next edit. Persistent
                   ;; layers are refreshed once typing pauses.
                   (document-layers-set! d
                     (map (lambda (entry) (cons (car entry) #f))
                          (remp (lambda (entry) (eq? (car entry) 'momentary)) (document-layers d))))
                   (notify "textDocument/didChange"
                     (json-object "textDocument"
                       (json-object "uri" (document-uri d) "version" (document-version d))
                       "contentChanges" (vector (json-object "text" (text (workspace 'lookup id))))))))))
            files))
        (set! snapshot current)))
    (define (drop-layer! d op)
      (document-layers-set! d (remp (lambda (x) (eq? (car x) op)) (document-layers d)))
      (set! repaint? #t))
    (define (paint! doc entry explicit?)
      (define op (car entry))
      (define tokens? (eq? op 'semantic))
      (define method (if tokens? "textDocument/semanticTokens/full" "textDocument/inlayHint"))
      (define source (text (workspace 'lookup (document-id doc))))
      (define params (json-object "textDocument" (json-object "uri" (document-uri doc))))
      (define (finish response)
        (guard (e (else (drop-layer! doc op) (raise e)))
          (unless response (error 'lsp "Server rejected display request"))
          (set-cdr! entry
            (if tokens?
                (semantic-runs source (field (field capabilities "semanticTokensProvider") "legend") response)
                (inlay-index source response)))
          (if explicit?
              (cond (tokens? (format "Semantic tokens on   ~a styled ranges" (length (cdr entry))))
                    ((eq? op 'momentary) "Inlay hints until next edit")
                    (else "Inlay hints on"))
              'redisplay)))
      (ask! op method (if tokens? params (cons (cons "range" (hint-range source)) params)) doc finish))
    (define (layer! doc op)
      (define layers (document-layers doc))
      (define tokens? (eq? op 'semantic))
      (cond
        ((assq op layers) (drop-layer! doc op) (if tokens? "Semantic tokens off" "Inlay hints off"))
        ((and tokens? (not (field (field capabilities "semanticTokensProvider") "full")))
         "Server does not provide full semantic tokens")
        ((and (not tokens?) (not (field capabilities "inlayHintProvider")))
         "Server does not provide inlay hints")
        (else
         (unless tokens? (drop-layer! doc (if (eq? op 'momentary) 'inlay 'momentary)))
         (let ((entry (cons op #f)))
           (document-layers-set! doc (cons entry (document-layers doc)))
           (paint! doc entry #t)
           (if tokens? "Requesting semantic tokens…" "Requesting inlay hints…")))))
    (define (update-layers!)
      ;; Only one outstanding request per peer. A foreground query always
      ;; supersedes a background refresh. Do not starve the input loop.
      (exists (lambda (d)
                (let ((entry (find (lambda (e) (not (cdr e))) (document-layers d))))
                  (and entry (begin (paint! d entry #f) #t))))
              docs))
    (define (request! op path p argument deliver)
      (cond
        ((and pending (eq? (request-op pending) 'initialize)) "Language server initializing…")
        (else
         (cancel!)
         (synchronize!)
         (let ((d (or (find-path path) (error 'lsp "Document unavailable"))))
           (case op
             ((start) (format "~a ready  ~a documents" (car argv) (length docs)))
             ((diagnostics) (ask! op #f #f d deliver) "Checking diagnostics…")
             ((inlay momentary semantic) (layer! d op))
             (else
              (let-values (((method params) (language-request op (document-uri d) view p argument
                                                             (document-diagnostics d))))
                (ask! op method params d deliver)
                (format "Requesting ~a…" op))))))))
    (define (poll! budget)
      (stream 'poll budget)
      (cond
        ((and pending (> (milliseconds) deadline))
         (if (eq? 'initialize (request-op pending)) (error 'lsp "Language server timed out")
             (begin
               (when (memq (request-op pending) '(semantic inlay momentary))
                 (drop-layer! (request-doc pending) (request-op pending)))
               (cancel!) "Language request timed out")))
        ((and pending (eq? 'initialize (request-op pending)))
         (let ((answer (request-answer pending)))
           (and answer
                (let* ((caps (field (field answer "result") "capabilities"))
                       (encoding (field caps "positionEncoding")))
                  (unless (and (list? caps) (or (not encoding) (equal? encoding "utf-16")))
                    (error 'lsp "Language server failed to initialize in UTF-16"))
                  (set! pending #f)
                  (set! capabilities caps)
                  (notify "initialized" '())
                  (synchronize!)
                  (format "~a ready  ~a documents" (car argv) (length docs))))))
        ((and pending (not (equal? snapshot (sources key))))
         (let ((layer? (memq (request-op pending) '(semantic inlay momentary))))
           (cancel!) (and (not layer?) "Stale language result discarded")))
        (pending
         (let* ((r pending) (answer (request-answer r))
                (diag (and (not (request-id r)) (document-diagnostics (request-doc r)))))
           (and (or answer diag)
                (begin
                  (set! pending #f)
                  ;; Run pickers and edits outside the transport guard.
                  (lambda ()
                    (when (and (field answer "error") (not (memq (request-op r) '(semantic inlay momentary))))
                      (error 'lsp "Language server rejected request"))
                    ((request-deliver r) (or diag (field answer "result"))))))))
        (else
         (when (>= (- (milliseconds) last-sync) 180) (synchronize!) (update-layers!))
         #f)))
    (lambda (op . args)
      (case op
        ((connect) (connect!))
        ((info)
         (let* ((title (format "~a   ~a   ~a document(s)   ~a" (path-last (car argv))
                               (if pending (request-op pending) 'ready) (length docs) (car key)))
                (detail
                  (with-output-to-string
                    (lambda ()
                      (display title) (newline) (newline)
                      (display "Synchronized documents\n")
                      (for-each (lambda (d) (printf "  ~a   v~a   ~s\n" (document-mode d) (document-version d)
                                                    (document-path d))) docs)
                      (display "\nServer capabilities\n")
                      (for-each (lambda (v) (when (cdr v) (printf "  ~s\n" (car v)))) capabilities)))))
           (vector (car args) title detail
             (with-output-to-string (lambda () (for-each (lambda (s) (display s) (newline)) (reverse events)))))))
        ((decorations inlays semantics)
         (let ((doc (find (lambda (d) (and (eq? (document-id d) (car args))
                                           (= (document-stamp d) (cadr args)))) docs)))
           (and doc
                (case op
                  ((decorations) (document-diagnostics doc))
                  ((semantics) (cond ((assq 'semantic (document-layers doc)) => cdr) (else #f)))
                  ((inlays) (cond ((assq 'inlay (document-layers doc)) => cdr)
                                  ((assq 'momentary (document-layers doc)) => cdr) (else #f)))))))
        ((stop) (stop!))
        ((running?) (and stream (or pending (stream 'busy?))))
        ((pending?) pending)
        ((initializing?) (and pending (eq? 'initialize (request-op pending))))
        ((expired?) (and empty-since (> (- (milliseconds) empty-since) 5000)))
        ((cancel)
         (when (and pending (memq (request-op pending) '(semantic inlay momentary)))
           (drop-layer! (request-doc pending) (request-op pending)))
         (cancel!))
        ((version)
         (let ((d (find-path (car args))))
           (and d (document-version d))))
        ((poll) (or (poll! (car args))
                    (and repaint? (begin (set! repaint? #f) 'redisplay))))
        (else (apply request! op args)))))

  (define-record-type session (fields key channel peer token))
  (define (make-language-service workspace view text remote-directory)
    (define sessions '())
    (define (connected? root)
      (exists (lambda (s) (equal? root (car (session-key s)))) sessions))
    (define-values (invalidate! sources) (make-sources workspace view remote-directory connected?))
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
        (let ((s (make-session key channel (make-peer channel key sources workspace view text) (gensym))))
          (set! sessions (cons s sessions))
          (call! s 'connect))))
    (define (request! op dir path mode p argument deliver)
      (define args (project-server-program dir mode))
      (define key (cons dir args))
      (define s (lookup key))
      (unless args (error 'lsp "No language server configured"))
      (unless (zero? (view 'scope)) (error 'lsp "Widen before querying the server"))
      (when (> (view 'size) 1048576) (error 'lsp "Buffer too large for language server"))
      (when (and (not (native-ssh-path? dir)) (file-symbolic-link? path))
        (error 'lsp "Open the original source file"))
      (cond
        ((or (not s) (eq? op 'reconnect))
         (unless (memq op '(start ensure reconnect)) (error 'lsp "Use C-c l s to connect this project"))
         (when s (remove! s))
         (start! key))
        ;; An explicit ensure must leave an outstanding query alone.
        ((eq? op 'ensure)
         (if ((session-peer s) 'initializing?) "Language server initializing…"
             (format "~a connected" (car args))))
        (else
         (invalidate! #f)
         (set! sessions (cons s (remq s sessions)))
         (call! s op path p argument deliver))))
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
    (define (info s) ((session-peer s) 'info (session-token s)))
    (lambda (op . args)
      (case op
        ((connections) (map info sessions))
        ((ready-for?)
         (and (connected? (car args))
              (let* ((dir (car args)) (program (project-server-program dir (cadr args)))
                     (key (cons dir program)) (peer (lookup key)))
                (and peer (not ((session-peer peer) 'initializing?))
                     (begin (invalidate! #f) (assq (caddr args) (or (sources key) '())))))))
        ((current-info)
         (let ((s (lookup (cons (car args) (project-server-program (car args) (cadr args))))))
           (unless s (error 'lsp "Connect to this project first"))
           (info s)))
        ((info stop-listed restart-listed)
         (let ((s (find (lambda (s) (eq? (session-token s) (car args))) sessions)))
           (unless s (error 'lsp "Connection no longer present. Refresh the list"))
           (case op
             ((info) (info s))
             ((stop-listed) (remove! s) "Language server stopped")
             (else (remove! s) (start! (session-key s))))))
        ((stop)
         (if (null? args) (begin (for-each remove! sessions) (invalidate! #t))
             (let ((s (lookup (cons (car args) (project-server-program (car args) (cadr args))))))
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
        ((decorations inlays semantics)
         (exists (lambda (s) (apply (session-peer s) op args)) sessions))
        ((poll) (and (pair? sessions) (poll!)))
        (else (apply request! op args))))))
