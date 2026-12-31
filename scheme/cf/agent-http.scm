;; SPDX-License-Identifier: GPL-3.0-or-later
;; Optional text providers. The editor controls the target and the history.
;; The worker receives one request on stdin, never an editor handle or argv key.
(library (cf agent-http)
  (export agent-http-request agent-http-program agent-http-result start-agent-chat!)
  (import (chezscheme) (cf hooks) (cf json) (cf rpc) (cf tools)
          (only (cf agent-runtime) runtime-instructions)
          (only (cf files) absolute-path) (only (cf programs) resolve-program))

  (define (agent-http-program)
    (let ((exe (resolve-program "python3"))
          (helper (absolute-path (path-build (path-parent (car (command-line))) "agent-http.py"))))
      (unless (and exe (file-regular? helper)) (error 'agent "Python 3 and agent-http.py are required"))
      (list exe "-I" "-u" helper)))

  (define (agent-http-request model stage payload)
    (define key (agent-model-key model))
    (define secret (guard (c (else #f)) (if (procedure? key) (key) key)))
    (unless (and (string? secret)
                 (for-all (lambda (c) (char<=? #\! c #\~)) (string->list secret)))
      (error 'agent "Missing or invalid API key. Check init.scm and your environment"))
    (json-object "style" (symbol->string (agent-model-style model))
                 "endpoint" (agent-model-endpoint model) "model" (agent-model-name model)
                 "key" secret "stage" (symbol->string stage)
                 (if (eq? stage 'chat) "messages" "payload") payload))
  (define (agent-http-result text)
    (let ((obj (json-read text)))
      (or (field obj "result") (error 'agent (or (field obj "error") "Missing provider response")))))

  ;; Resend only complete exchanges from this connection. Failed, interrupted
  ;; and superseded turns never become context, even though visible locally.
  (define (start-agent-chat! channel root emit! initial-role)
    (define model #f)
    (define role #f)
    (define program (agent-http-program))
    (define stream #f)
    (define history '())
    (define deadline 0)
    (define (stop!)
      (when stream (tool-stop! channel) (set! stream #f)))
    (define (select! next reset?)
      (when stream (error 'agent "Finish or interrupt the current turn first"))
      (let* ((stage (case next ((agent) 'execute) ((plan) 'plan) (else 'chat)))
             (configured (editor-tool 'agent stage))
             (target (if (agent-model? configured) configured (editor-tool 'agent 'chat))))
        (unless (agent-model? target) (error 'agent "Configure (editor-agent-model! 'chat ...) in init.scm"))
        ;; Crossing a provider boundary never forwards an earlier transcript.
        (when (or reset? (not (eq? target model)) (not (eq? (not role) (not next))))
          (set! history '()))
        (set! model target)
        (set! role next)
        (emit! 'model #f (agent-model-name model))
        (emit! 'transport #f (symbol->string (agent-model-style model)))))
    (define (send! prompt snap attachment scheme?)
      (define key (gensym))
      (define user (json-object "role" "user" "content" prompt))
      ;; The attachment is untrusted user data. Never place it in the
      ;; instructions, local transcript or subsequent request history.
      (define current
        (if attachment
            (json-object "role" "user" "content"
              (json-write (json-object "request" prompt "source" attachment)))
            user))
      (define answer (open-output-string))
      (define size 0)
      (define (receive! event)
        (cond
          ((field event "error") => (lambda (s) (error 'agent s)))
          ((field event "delta") =>
           (lambda (text)
             (set! size (+ size (string-length text)))
             (when (> size (if (eq? role 'agent) 16384 262144))
               (error 'agent "Model reply too long"))
             (unless (eq? role 'agent) (emit! 'delta key text))
             (display text answer)))
          ((field event "done")
           (let ((text (get-output-string answer)))
             (when (zero? (string-length text)) (error 'agent "No text in the model response"))
             (stop!)
             (case role
               ((agent) (emit! (if scheme? 'scheme-proposal 'proposal) snap text))
               ((plan) (emit! 'plan key text))
               (else (emit! 'answer key text)))
             ;; Neither source-bearing exchanges nor Scheme drafts are
             ;; automatically forwarded as future conversational context.
             (unless (or attachment scheme?)
              (let trim ((xs (cons (list user (json-object "role" "assistant" "content" text)) history))
                        (in 0) (n 0) (kept '()))
               (let ((size (if (null? xs) in
                               (+ in (apply + (map (lambda (m) (string-length (field m "content"))) (car xs)))))))
                 (if (or (null? xs) (= n 8) (> size 131072))
                     (set! history (reverse kept))
                     (trim (cdr xs) size (+ 1 n) (cons (car xs) kept))))))))
          (else (error 'agent "Unexpected HTTP event"))))
      (let* ((messages (list->vector (append (apply append (reverse history)) (list current))))
             (request (agent-http-request model 'chat messages))
             (next (make-json-line-stream channel receive!)))
        (next 'send (if role
                        (cons (cons "instructions" (runtime-instructions (if scheme? 'scheme role) snap)) request)
                        request))
        (tool-start! channel root program)
        (set! stream next)
        (set! deadline (+ (milliseconds) 120000))
        (emit! 'user #f prompt)))
    (select! initial-role #t)
    (lambda (op . args)
      (case op
        ((phase) (if stream 'running 'ready))
        ((select) (apply select! args))
        ((send) (apply send! args))
        ((poll)
         (when stream
           (guard (c (else (stop!) (emit! 'error #f (if (message-condition? c) (condition-message c) "HTTP request failed"))))
             (when (> (milliseconds) deadline) (error 'agent "HTTP request timed out"))
             ;; The final event closes the channel. Never read past it.
             (stream 'poll 1))))
        ((interrupt) (and stream (begin (stop!) (emit! 'info #f "Interrupted") "Interrupted")))
        ((close) (stop!))))))
