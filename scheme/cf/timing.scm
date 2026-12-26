;; SPDX-License-Identifier: GPL-3.0-or-later
;; The isolated Cocoa benchmark installs a sink for the life of its
;; process. No clock reads, FFI calls or input data in normal sessions.
(library (cf timing)
  (export install-input-timer! input-phase)
  (import (chezscheme))
  (define sink #f)
  (define (install-input-timer! proc)
    (unless (or (not proc) (procedure? proc)) (error 'timing "Expected a procedure or #f"))
    (set! sink proc))
  (define (input-phase name)
    (when sink (sink name))))
