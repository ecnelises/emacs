;; SPDX-License-Identifier: GPL-3.0-or-later
;; The GTK and Win32 lists have an index for every match. Native paint
;; requests only the labels it needs, synchronously on the editor thread.
(library (cf desktop-picker)
  (export call-with-desktop-picker)
  (import (chezscheme) (only (cf orderless) display-label))

  (define (call-with-desktop-picker title run)
    (define open (foreign-procedure "cf_desktop_pick_begin" (string) int))
    (define close (foreign-procedure "cf_desktop_pick_end" () void))
    (define model (foreign-procedure "cf_desktop_pick_model" (uptr size_t size_t) int))
    (define wait (foreign-procedure "cf_desktop_pick" (string int boolean u8*) int))
    (define labels '#())
    ;; A callback may allocate and collect while the native dialog is
    ;; running. Pin the entry and reply storage through dialog teardown.
    (define fields (make-bytevector 16))
    (define reader
      (foreign-callable
        (lambda (row dest capacity)
          ;; Never unwind through the native event loop. A stale native
          ;; row request has no label and cannot select another target.
          (guard (e (else 0))
            (if (>= row (vector-length labels)) 0
                (let* ((s (display-label (vector-ref labels row)))
                       (bytes (string->utf8 s)) (n (bytevector-length bytes)))
                  (if (> n capacity) 0
                      (do ((i 0 (+ i 1))) ((= i n) n)
                        (foreign-set! 'unsigned-8 dest i (bytevector-u8-ref bytes i))))))))
        (size_t uptr size_t) size_t))
    (define (publish rows total)
      (set! labels rows)
      (when (zero? (model (foreign-callable-entry-point reader) (vector-length labels) total))
        (error 'gui "Cannot display picker results")))
    (define (select query index preview?)
      (let ((action (wait query index preview? fields)))
        (when (zero? action) (error 'gui "Cancelled"))
        (values action (bytevector-s64-native-ref fields 0) (bytevector-s64-native-ref fields 8))))
    (dynamic-wind
      (lambda ()
        (when (zero? (open title)) (error 'gui "Cannot open the picker"))
        (lock-object fields)
        (lock-object reader))
      (lambda () (run publish select))
      (lambda ()
        (close)
        (unlock-object reader)
        (unlock-object fields)))))
