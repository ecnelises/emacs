;; SPDX-License-Identifier: GPL-3.0-or-later
;; Each pair shares a link between light and dark, regardless of the active
;; font, gutter or code mode. Solarized sets the terminal paper and ink.
(library (cf palette)
  (export editor-theme! choose-theme! theme-appearance theme-rgb theme-tty)
  (import (chezscheme) (cf hooks) (cf files) (only (cf orderless) orderless-filter))

  (define-record-type palette (fields appearance rgb tty))
  (define choices (make-eq-hashtable))
  (define names
    '#(system lacold-blue-light lacold-blue-dark lacold-green-light lacold-green-dark
       lacold-orange-light lacold-orange-dark lacold-pink-light lacold-pink-dark
       lacold-purple-light lacold-purple-dark solarized-light solarized-dark))
  (define labels (vector-map symbol->string names))
  (define (solarized? name) (memq name '(solarized-light solarized-dark)))
  (define (store! name brightness tty foreground background cursor selection shadow
                  gutter error-color string number function keyword)
    ;; Native-order words are copied by the AppKit adapter during appearance
    ;; changes. The syntax categories are shared with the terminal renderer.
    (let ((data (make-bytevector 76 0)))
      (for-each
        (lambda (i color) (bytevector-u32-native-set! data (* 4 i) color))
        (iota 11) (list foreground background cursor selection shadow gutter
                        error-color string number function keyword))
      ;; Optional Org accents, in the face order used by both adapters.
      (when (solarized? name)
        (for-each (lambda (i color) (bytevector-u32-native-set! data (* 4 (+ 11 i)) color))
                  (iota 8) '(#x268bd2 #x2aa198 #x6c71c4 #xb58900 #xd33682 #x859900 #xcb4b16 #xdc322f)))
      (hashtable-set! choices name (make-palette brightness data tty))))
  (define (lacold! light dark light-key dark-key accent on-dark region dark-region)
    (store! light 1 (vector 0 light-key 238 245 238 238 160)
            #x46484a #xf7f7f7 accent region #x878a8d #xaeb1b3 #xaa4949
            #x46484a #x46484a #x46484a accent)
    (store! dark 2 (vector 0 dark-key 252 242 252 252 203)
            #xcacbcc #x1e1f20 on-dark dark-region #x6c6e70 #x4f5256 #xd57171
            #xcacbcc #xcacbcc #xcacbcc on-dark))

  ;; Lacold 0.1.0 Workbench faces, compressed to the accent and region
  ;; values that vary between the five colorways.
  (define initialized
    (begin
      (hashtable-set! choices 'system (make-palette 0 (make-bytevector 76 0) '#(0 5 2 8 3 6 1)))
      (lacold! 'lacold-blue-light   'lacold-blue-dark    25  67 #x3874ac #x6899c2 #xdce8f3 #x344657)
      (lacold! 'lacold-green-light  'lacold-green-dark   29  72 #x2f7653 #x75ac8d #xd3e7dc #x34513f)
      (lacold! 'lacold-orange-light 'lacold-orange-dark 130 173 #x9a4d16 #xd78a50 #xeed9c9 #x563b2c)
      (lacold! 'lacold-pink-light   'lacold-pink-dark   125 175 #xa23b72 #xd47ba8 #xedd4e2 #x563548)
      (lacold! 'lacold-purple-light 'lacold-purple-dark  61 140 #x6f55a3 #xa18bcf #xe1d8ed #x493c5d)
      (store! 'solarized-light 1 '#(0 100 30 245 166 32 160)
              #x657b83 #xfdf6e3 #x586e75 #xeee8d5 #x93a1a1 #x93a1a1 #xdc322f
              #x2aa198 #xcb4b16 #x268bd2 #x859900)
      (store! 'solarized-dark 2 '#(0 106 36 244 166 32 160)
              #x839496 #x002b36 #x93a1a1 #x073642 #x586e75 #x586e75 #xdc322f
              #x2aa198 #xcb4b16 #x268bd2 #x859900)))
  (define (canonical name)
    (case name
      ((light ia-light lacold-light) 'lacold-blue-light)
      ((dark ia-dark lacold-dark) 'lacold-blue-dark)
      ((solarized) 'solarized-light)
      (else name)))
  (define (active)
    (hashtable-ref choices (canonical (vector-ref (display-options) 0)) #f))
  (define (theme-appearance) (palette-appearance (active)))
  (define (theme-rgb) (palette-rgb (active)))
  (define (theme-tty) (palette-tty (active)))
  (define (decode text)
    (and text (<= (string-length text) 128)
         (let trim ((a 0) (b (string-length text)))
           (cond ((= a b) #f)
                 ((char-whitespace? (string-ref text a)) (trim (+ a 1) b))
                 ((char-whitespace? (string-ref text (- b 1))) (trim a (- b 1)))
                 (else
                  (let ((name (canonical (string->symbol (substring text a b)))))
                    (and (hashtable-contains? choices name) name)))))))
  (define (load-preference path)
    (let* ((read! (foreign-procedure "cf_theme_read" (string u8* size_t) int))
           (data (make-bytevector 129))
           (n (read! path data 129)))
      (cond ((= n -1) #f)
            ((< n 1) 'invalid)
            (else
             (let ((part (make-bytevector n)))
               (bytevector-copy! data 0 part 0 n)
               (let ((s (utf8->string part)))
                 (if (bytevector=? part (string->utf8 s)) s 'invalid)))))))

  ;; Persist only on an explicit interactive change. An invalid or unsafe
  ;; state file remains untouched. Save against the original bytes, rejecting
  ;; an intervening write from another editor or an external theme command.
  (define (editor-theme! fallback . state)
    (define default (canonical fallback))
    (define raw-path (and (pair? state) (car state)))
    ;; #f retains editor-display!'s theme when there is no saved choice.
    (unless (and (or (not fallback) (hashtable-contains? choices default)) (<= (length state) 1)
                 (or (not raw-path)
                     (and (string? raw-path) (path-absolute? raw-path)
                          (not (memv #\nul (string->list raw-path)))
                          (equal? (path-last raw-path) "theme.local"))))
      (error 'editor-theme! "Expected a theme name and optional absolute theme.local path"))
    (let* ((path (and raw-path (string->immutable-string raw-path)))
           (forced (decode (getenv "CONFIG_THEME")))
           (previous (and path (not forced) (guard (c (else 'invalid)) (load-preference path))))
           (stored (and (string? previous) (decode previous))))
      (install-theme! (or forced stored default)
        (and path
             (lambda (choice)
               (cond (forced " (CONFIG_THEME overrides restart)")
                     ((and previous (not stored)) " (unsafe or invalid theme.local ignored)")
                     (else
                      (let ((content (string-append (symbol->string choice) "\n")))
                        (save-text path previous content)
                        (set! previous content)
                        (set! stored choice)
                        ""))))))))

  (define (choose-theme! ctx op)
    (define current (vector-ref (display-options) 0))
    (define i (let loop ((k 0))
                (if (eq? (canonical current) (vector-ref names k)) k (loop (+ k 1)))))
    (define choice
      (cond ((solarized? op) op)
            ((eq? op 'load-theme)
             (ctx 'pick "Load theme" (orderless-filter (map cons (vector->list labels) (vector->list names)))))
            ((eq? op 'theme) (vector-ref names (ctx 'choose "Theme" labels i)))
            ((eq? current 'dark) 'light)
            ((memq current '(system light)) 'dark)
            (else (vector-ref names (+ i (if (odd? i) 1 -1))))))
    (let* ((writer (theme-writer))
           (status (if writer (writer (canonical choice)) "")))
      (set-display-option! 0 choice)
      (format "Theme ~a~a" choice status))))
