;; SPDX-License-Identifier: GPL-3.0-or-later
(library (cf peer)
  (export profile-serve peer-round peer-slot peer-revision peer-cursor
          peer-size peer-value peer-error peer-same-session?
          profile-consumer (rename (make-peer make-local-peer)))
  (import (chezscheme))

  ;; A view is immutable. Reusing an old view sends its old revision,
  ;; so an intervening edit or cursor move yields a stale reply.
  (define-record-type peer
    (fields exchange slot revision cursor size value))

  (define (peer-same-session? a b)
    (eq? (peer-exchange a) (peer-exchange b)))

  (define (peer-error peer)
    (let ((v (peer-value peer)))
      (and (vector? v) (= 2 (vector-length v))
           (equal? (vector-ref v 0) "error") (vector-ref v 1))))

  ;; The loader stages commands before publication. No stdin or sidecar
  ;; fallback is allowed outside a profile installation.
  (define profile-consumer (make-parameter #f))
  (define profile-serve
    (case-lambda
      ((commands) (profile-serve '#() '#() commands))
      ((settings bindings commands)
       (unless (profile-consumer) (error 'profile "No active profile loader"))
       ((profile-consumer) settings bindings commands))))

  ;; Each request is #(view operation argument ...). One operation per
  ;; slot, with results in request order. The editor validates edits.
  (define (peer-round first . more)
    (let* ((requests (cons first more))
           (exchange (peer-exchange (vector-ref first 0)))
           (seen '()))
      (define (request row)
        (let* ((view (vector-ref row 0)) (slot (peer-slot view))
               (op (vector-ref row 1)))
          (unless (and (eq? exchange (peer-exchange view))
                       (not (memv slot seen)) (peer-revision view)
                       (memq op '(read line line-at line-range move edit copy-range replace-from submit discard
                                  navigate utf16-position utf16-at
                                  services window process process-read file file-read)))
            (error 'peer-round "invalid peer operation" slot op))
          (set! seen (cons slot seen))
          (apply vector slot (symbol->string op) (peer-revision view)
                 (cddr (vector->list row)))))
      (let ((results (exchange "batch" (list->vector (map request requests)))))
        (unless (equal? (map (lambda (row) (peer-slot (vector-ref row 0))) requests)
                        (map peer-slot (vector->list results)))
          (error 'peer-round "unexpected reply slots"))
        results))))
