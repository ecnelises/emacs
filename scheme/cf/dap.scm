;; SPDX-License-Identifier: GPL-3.0-or-later
;; One interactive debug adapter on stdio. Requests may complete out of
;; order. In particular launch can finish before or after configurationDone.
(library (cf dap)
  (export make-adapter dap-array dap-text dap-id)
  (import (chezscheme) (cf json) (cf tools) (cf rpc))
  (define channel 32)
  (define (dap-array object name limit)
    (let ((v (field object name)))
      (unless (and (vector? v) (<= (vector-length v) limit))
        (error 'dap (format "Expected at most ~a ~a" limit name)))
      (vector->list v)))
  (define (dap-id obj key)
    (let ((n (field obj key)))
      (unless (and (fixnum? n) (>= n 0)) (error 'dap "Invalid debug adapter reference"))
      n))
  (define (dap-text s)
    (if (string? s)
        (list->string
          (map (lambda (c) (if (eq? 'Cc (char-general-category c)) #\space c))
               (string->list (substring s 0 (min (string-length s) 4096)))))
        "?"))
  (define-record-type request (fields command deadline finish failure))
  (define (make-adapter root argv event!)
    (define id 0)
    (define pending (make-eqv-hashtable))
    (define closing? #f)
    (define closed? #f)
    (define (next) (set! id (+ id 1)) id)
    (define (reply! msg)
      (define seq (dap-id msg "request_seq"))
      (define r (hashtable-ref pending seq #f))
      (define body (or (field msg "body") '()))
      (when r
        (hashtable-delete! pending seq)
        (unless (equal? (field msg "command") (request-command r)) (error 'dap "Mismatched debugger response"))
        (cond
          ((equal? "disconnect" (request-command r)) (set! closed? #t))
          (closing? (void))
          ((eq? #t (field msg "success")) ((request-finish r) body))
          (else
           ((request-failure r)
             (format "~a failed. ~a" (request-command r)
                     (dap-text (or (field (field body "error") "format") (field msg "message")
                                   "Check the program and adapter configuration"))))))))
    (define (receive! msg)
      (cond
        ((equal? (field msg "type") "response") (reply! msg))
        (closing? (void))
        ((equal? (field msg "type") "event") (event! (field msg "event") (or (field msg "body") '())))
        (else
         ;; Never execute reverse runInTerminal or startDebugging requests.
         (stream 'send
           (json-object "seq" (next) "type" "response" "request_seq" (dap-id msg "seq")
                        "command" (field msg "command") "success" #f "message" "Client request unavailable")))))
    (define stream (make-debug-stream channel receive!))
    (define (request! name args finish . failure)
      (define seq (next))
      (when (> (hashtable-size pending) 512) (error 'dap "Too many debugger requests"))
      (stream 'send (json-object "seq" seq "type" "request" "command" name "arguments" args))
      (hashtable-set! pending seq
        (make-request name (+ (milliseconds) (if (equal? name "launch") 30000 10000)) finish
                      (if (pair? failure) (car failure) (lambda (s) (error 'dap s))))))
    (define (poll!)
      (unless closed?
        (stream 'poll 8)
        (when (stream 'ended?) (set! closed? #t))
        (let ((now (milliseconds)))
          (vector-for-each
            (lambda (key)
              (let ((r (hashtable-ref pending key #f)))
                (when (and r (> now (request-deadline r)))
                  (hashtable-delete! pending key)
                  ((request-failure r) (format "~a timed out" (request-command r))))))
            (hashtable-keys pending)))))
    (define (stop!)
      ;; Permit the adapter to dispose of the process it launched. Bound
      ;; shutdown even when an adapter stops reading, then reap the group.
      (unless closed?
        (set! closing? #t)
        (guard (e (else (void)))
          (request! "disconnect" (json-object "terminateDebuggee" #t) values)
          (let ((until (+ (milliseconds) 1000)))
            (let loop ()
              (stream 'poll 8)
              (unless (or closed? (stream 'ended?) (> (milliseconds) until))
                (tool-wait! until) (loop))))))
      (set! closed? #t)
      (tool-stop! channel))
    (tool-start! channel root argv)
    (lambda (op . args)
      (case op
        ((request) (apply request! args))
        ((poll) (poll!))
        ((pending?) (or (> (hashtable-size pending) 0) (stream 'busy?)))
        ((closed?) closed?)
        ((stop) (stop!)))))
)
