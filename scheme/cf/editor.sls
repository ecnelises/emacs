;; SPDX-License-Identifier: GPL-3.0-or-later
(library (cf editor)
  (export editor-request editor-query buffer-line-at buffer-line-range
          buffer-fold-chunks buffer-copy! buffer-replace-from! insert-resource! window-navigate!)
  (import (chezscheme) (cf peer))

  ;; A mutation returns the next immutable view.  Always check the slot
  ;; before using its result or issuing another request at its revision.
  (define (editor-request view op . args)
    (let ((reply (vector-ref (peer-round (apply vector view op args)) 0)))
      (when (peer-error reply)
        (error 'editor-request "operation failed" op (peer-slot view) (peer-error reply)))
      reply))

  (define (editor-query view op . args)
    (peer-value (apply editor-request view op args)))

  ;; Return four values: line number, total lines, start and exclusive end.
  (define (buffer-line-at view offset)
    (apply values (vector->list (editor-query view 'line-at offset))))

  (define (buffer-line-range view line)
    (apply values (vector->list (editor-query view 'line-range line))))

  ;; Match the chunk interface of (cf snapshot) without moving point.
  (define (buffer-fold-chunks view step seed)
    (let ((size (peer-size view)))
      (let loop ((start 0) (state seed))
        (if (= start size) state
            (let* ((end (min size (+ start 8192)))
                   (text (editor-query view 'read start end)))
              (loop end (step state start text)))))))

  ;; Send coordinates only.  The host slices the immutable source before
  ;; insertion, so copying inside the same range is well defined.
  (define (buffer-copy! view source start end at)
    (unless (memq source '(buffer file process))
      (error 'buffer-copy! "unknown source" source))
    (editor-request view 'copy-range (symbol->string source) start end at))

  ;; Transaction sources are immutable at revision zero.  Target offsets
  ;; refer to the current private branch.  The payload stays in Emacs.
  (define (buffer-replace-from! target a b source start end)
    (unless (and (eqv? 0 (peer-revision source)) (peer-same-session? target source))
      (error 'buffer-replace-from! "expected an original view from this invocation"))
    (editor-request target 'replace-from (peer-slot source) start end a b))

  (define (insert-resource! view source)
    (let ((size (case source
                  ((file) (vector-ref (editor-query view 'file) 0))
                  ((process) (vector-ref (editor-query view 'process) 2))
                  (else (error 'insert-resource! "expected file or process")))))
      (unless size (error 'insert-resource! "no process output buffer"))
      (buffer-copy! view source 0 size (peer-cursor view))))

  ;; This seals a slot.  The host checks freshness after the handler returns.
  (define window-navigate!
    (case-lambda
      ((view point) (editor-request view 'navigate point))
      ((view point start) (editor-request view 'navigate point start)))))
