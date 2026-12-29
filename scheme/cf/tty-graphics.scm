;; SPDX-License-Identifier: GPL-3.0-or-later
;; Opt-in one-row Org image samples. Neither file names nor arbitrary
;; file bytes go to the terminal. Keep the ordinary text projection.
(library (cf tty-graphics)
  (export make-tty-graphics)
  (import (chezscheme) (cf files) (only (cf source) find-string))

  (define width 24)
  (define height 6)

  ;; Sample uncompressed 24-bit Windows BMPs directly. Never allocate
  ;; from image dimensions. Handle padded, bottom-up and top-down rows.
  (define (bitmap bytes)
    (define (word i) (bytevector-u16-ref bytes i 'little))
    (define (int i) (bytevector-s32-ref bytes i 'little))
    (and (>= (bytevector-length bytes) 54) (= (word 0) #x4d42)
         (= (int 14) 40) (= (word 26) 1) (= (word 28) 24) (zero? (int 30))
         (let* ((offset (int 10)) (w (int 18)) (h (abs (int 22)))
                (stride (* 4 (div (+ (* 3 w) 3) 4))))
           (and (>= offset 54) (> w 0) (> h 0)
                (<= (+ offset (* stride h)) (bytevector-length bytes))
                (let ((pixels (make-vector (* width height))))
                  (do ((y 0 (+ y 1))) ((= y height) pixels)
                    (let* ((row (div (* y h) height))
                           (start (+ offset (* stride (if (< (int 22) 0) row (- h row 1))))))
                      (do ((x 0 (+ x 1))) ((= x width))
                        (let ((i (+ start (* 3 (div (* x w) width)))))
                          (vector-set! pixels (+ (* y width) x)
                            (+ (bytevector-u8-ref bytes i)
                               (* 256 (bytevector-u8-ref bytes (+ i 1)))
                               (* 65536 (bytevector-u8-ref bytes (+ i 2))))))))))))))

  (define (image-id row) (+ 1 row (* 65536 (modulo (get-process-id) 65535))))
  (define (kitty row pixels)
    (define alphabet "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")
    (printf "\x1b;_Ga=T,q=2,f=24,s=~a,v=~a,i=~a,c=6,r=1,C=1;" width height (image-id row))
    (vector-for-each
      (lambda (rgb)
        (for-each (lambda (shift)
                    (write-char (string-ref alphabet (bitwise-bit-field rgb shift (+ shift 6)))))
                  '(18 12 6 0)))
      pixels)
    (display "\x1b;\\"))

  ;; A Sixel column encodes six vertical dots. Paint eight independent
  ;; RGB planes at the same origin, then restore the terminal cursor.
  (define (sixel pixels)
    (define (channel c bit) (if (bitwise-bit-set? c bit) 100 0))
    (define (color p)
      (+ (if (bitwise-bit-set? p 23) 4 0) (if (bitwise-bit-set? p 15) 2 0)
         (if (bitwise-bit-set? p 7) 1 0)))
    (printf "\x1b;P0;1;0q\"1;1;~a;~a" width height)
    (do ((c 0 (+ c 1))) ((= c 8))
      (unless (zero? c) (display "$"))
      (printf "#~a;2;~a;~a;~a" c (channel c 2) (channel c 1) (channel c 0))
      (do ((x 0 (+ x 1))) ((= x width))
        (let loop ((y 0) (bits 0))
          (if (= y height) (write-char (integer->char (+ 63 bits)))
              (loop (+ y 1)
                (if (= c (color (vector-ref pixels (+ x (* width y)))))
                    (+ bits (ash 1 y)) bits))))))
    (display "\x1b;\\"))

  (define (make-tty-graphics mode)
    (define cache (make-hashtable string-hash string=?))
    (define remaining 0)
    (define drawn (make-eqv-hashtable))
    (define (sample document name)
      (guard (e (else #f))
        (and (not (ssh-path? document)) (string=? name (path-last name))
             (not (path-absolute? name)) (string-ci=? (path-extension name) "bmp")
             (let* ((path (path-build (path-parent (absolute-path document)) name))
                    (stamp (file-version path)) (saved (hashtable-ref cache path #f)))
               (and stamp
                    (if (and saved (equal? stamp (car saved))) (cdr saved)
                        (let ((pixels (bitmap (load-bytes path 1048576))))
                          (when (>= (hashtable-size cache) 16) (hashtable-clear! cache))
                          (hashtable-set! cache path (cons stamp pixels))
                          pixels)))))))
    (define (emit row col document items . deferred)
      (when (and (positive? remaining) items (not (hashtable-contains? drawn row)))
        (let ((image (find (lambda (v) (and (> (vector-length v) 3) (eq? (vector-ref v 3) 'image))) items)))
          (when image
            (set! remaining (- remaining 1))
            (let ((pixels (sample document (vector-ref image 2))))
              (when pixels
                (hashtable-set! drawn row #t)
                (if (and (pair? deferred) (car deferred) (eq? mode 'sixel))
                    (vector-set! (car deferred) row
                      (with-output-to-string
                        (lambda ()
                          (printf "\x1b;7\x1b;[~a;~aH" (+ row 1) col)
                          (sixel pixels)
                          (display "\x1b;8"))))
                    (begin
                      (printf "\x1b;7\x1b;[~aG" col)
                      (if (eq? mode 'kitty) (kitty row pixels) (sixel pixels))
                      (display "\x1b;8")))))))))
    (define (erase row line)
      ;; Sixel rows are erased by the editor's EL 2. Kitty placements
      ;; outlive text and require an explicit, image-specific deletion.
      (when (and (eq? mode 'kitty) line (find-string line "\x1b;_Ga=T," 0))
        (printf "\x1b;_Ga=d,d=I,q=2,i=~a;\x1b;\\" (image-id row))))
    (values (lambda () (set! remaining 16) (hashtable-clear! drawn)) emit erase))
)
