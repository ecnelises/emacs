;; SPDX-License-Identifier: GPL-3.0-or-later
;; Built-in themes are immutable templates. Profile definitions live in
;; the staged runtime, never in the process-wide table.
(library (cf palette)
  (export editor-theme! define-theme! theme-names current-theme choose-theme! update-system-theme!
          theme-appearance theme-rgb theme-tty theme-accents theme-paper?)
  (import (chezscheme) (cf hooks) (cf files) (cf lacold-themes) (cf vscode-themes)
          (only (cf scope) runtime-ref runtime-set! scope-binding!)
          (only (cf orderless) orderless-filter)
          (only (cf minibuffer) make-pick-preview))
  (define-record-type palette (fields appearance rgb tty accents paper))
  (define slots '(foreground background cursor selection comment gutter error
                  string number function keyword blue teal purple ochre magenta green indigo red
                  method type parameter macro))
  ;; Rev adaptations in slot order, with eight Org accents before semantic colors.
  (define additional-themes
    '(;; GitHub VS Code 6.8.0, Primer 11.10.1. Blend selections at 40%.
      (github-light 1
       #x1f2328 #xffffff #x0969da #xbbdfff #x59636e #x59636e #xd1242f #x0a3069 #x0550ae #x6639ba #xcf222e
       #x0550ae #x1b7c83 #x6639ba #x953800 #x8250df #x1a7f37 #x0969da #xd1242f
       #x6639ba #x0550ae #x1f2328 #xcf222e)
      (github-dark 2
       #xf0f6fc #x0d1117 #x4493f8 #x1e4273 #x9198a1 #x9198a1 #xf85149 #xa5d6ff #x79c0ff #xd2a8ff #xff7b72
       #x79c0ff #x39c5cf #xd2a8ff #xffa657 #xbe8fff #x3fb950 #x58a6ff #xf85149
       #xd2a8ff #x79c0ff #xf0f6fc #xff7b72)
      (github-dark-dimmed 2
       #xd1d7e0 #x212830 #x539bf5 #x2e4d78 #x9198a1 #x9198a1 #xe5534b #x96d0ff #x6cb6ff #xdcbdfb #xf47067
       #x6cb6ff #x39c5cf #xdcbdfb #xf69d50 #xb083f0 #x57ab5a #x539bf5 #xe5534b
       #xdcbdfb #x6cb6ff #xd1d7e0 #xf47067)
      ;; Xcode Default. Composite translucent plain text over the editor background.
      (xcode-light 1
       #x262626 #xffffff #x0f68a0 #xa4cdff #x5d6c79 #x6c6c6c #xf74a4a #xc41a16 #x1c00cf #x326d74 #x9b2393
       #x0f68a0 #x326d74 #x3900a0 #x815f03 #x9b2393 #x277e1e #x6c36a9 #xc41a16
       #x326d74 #x1c464a #x326d74 #x643820)
      (xcode-dark 2
       #xddddde #x1f1f24 #x41a1c0 #x515b70 #x6c7986 #x808080 #xf74a4a #xfc6a5d #xd0bf69 #x67b7a4 #xfc5fa3
       #x41a1c0 #x67b7a4 #xd0a8ff #xbf8555 #xfc5fa3 #x4fc941 #xa167e6 #xfc6a5d
       #x67b7a4 #x9ef1dd #x67b7a4 #xfd8f3f)
      (gruvbox-light 1
       #x3c3836 #xfbf1c7 #x504945 #xebdbb2 #x928374 #xa89984 #x9d0006 #x79740e #x8f3f71 #x79740e #x9d0006
       #x076678 #x427b58 #x8f3f71 #xb57614 #xaf3a03 #x79740e #x458588 #x9d0006)
      (gruvbox-dark 2
       #xebdbb2 #x282828 #xfbf1c7 #x504945 #x928374 #x7c6f64 #xfb4934 #xb8bb26 #xd3869b #xb8bb26 #xfb4934
       #x83a598 #x8ec07c #xd3869b #xfabd2f #xfe8019 #xb8bb26 #x458588 #xfb4934)
      (nord 2
       #xd8dee9 #x2e3440 #xd8dee9 #x434c5e #x616e88 #x4c566a #xbf616a #xa3be8c #xb48ead #x88c0d0 #x81a1c1
       #x81a1c1 #x8fbcbb #xb48ead #xebcb8b #xd08770 #xa3be8c #x88c0d0 #xbf616a)
      (dracula 2
       #xf8f8f2 #x282a36 #xf8f8f2 #x44475a #x6272a4 #x6272a4 #xff5555 #xf1fa8c #xbd93f9 #x50fa7b #xff79c6
       #x8be9fd #x50fa7b #xbd93f9 #xffb86c #xff79c6 #x50fa7b #xf1fa8c #xff5555)
      (monokai 2
       #xf8f8f2 #x272822 #xf8f8f0 #x575c5a #x88846f #x90908a #xf44747 #xe6db74 #xae81ff #xa6e22e #xf92672
       #x819aff #x66d9ef #xae81ff #xfd971f #xf92672 #xa6e22e #xe6db74 #xf44747)))
  (define builtins
    (append '(system) (map car lacold-themes) '(solarized-light solarized-dark)
            (map car modern-lacold-themes) (map car catppuccin-themes) (map car additional-themes)))
  ;; Keep the selected pair in the profile and on disk. Only resolve
  ;; it to a concrete palette at display time, including during preview.
  (define automatic
    (cons '(catppuccin-auto catppuccin-latte catppuccin-mocha)
      (map (lambda (family)
           (map (lambda (suffix) (string->symbol (format "~a-~a" family suffix)))
                '(auto light dark)))
         '(lacold-rainbow lacold-blue lacold-green lacold-orange lacold-pink lacold-purple solarized
           github xcode lacold-air lacold-paper lacold-pure lacold-sage gruvbox))))
  (define (theme-names)
    (append builtins (map car automatic) (map car (reverse (runtime-ref 'user-themes)))))
  (define dark? #f)
  (define (update-system-theme! dark)
    (and (not (eq? dark? dark))
         (begin (set! dark? dark)
                (and (assq (current-theme) automatic) #t))))
  (define (resolve name)
    (let ((pair (assq name automatic)))
      (if pair (if dark? (caddr pair) (cadr pair)) name)))
  (define choices (make-eq-hashtable))
  (define (solarized? name) (memq name '(solarized-light solarized-dark)))
  ;; Older palettes share function, teal, foreground and blue respectively.
  (define (complete rgb)
    (if (= (length rgb) 19)
        (append rgb (map (lambda (i) (list-ref rgb i)) '(9 12 0 11)))
        rgb))
  (define (pack rgb)
    (let ((data (make-bytevector (* 4 (length slots)) 0)))
      (for-each (lambda (i c) (bytevector-u32-native-set! data (* 4 i) c))
                (iota (length slots)) rgb)
      data))
  ;; Keep the established xterm indices for the single-accent variants.
  (define indexed
    '((blue 25 67) (green 29 72) (orange 130 173) (pink 125 175)
      (purple 61 140)))
  (define (install-lacold! row)
    (let* ((name (car row)) (light? (= 1 (cadr row)))
           (key (find (lambda (r) (eq? name (string->symbol
                    (format "lacold-~a-~a" (car r) (if light? "light" "dark"))))) indexed))
           (fg (if light? 238 252))
           (tty (vector 0 ((if light? cadr caddr) key)
                        fg (if light? 245 242) fg fg (if light? 160 203))))
      (hashtable-set! choices name (make-palette (cadr row) (pack (complete (cddr row))) tty
        (if light? '#(0 25 30 97 130 125 28 61 160 238 30 238 25)
                   '#(0 75 80 183 215 212 114 111 203 252 80 252 75)) #f))))
  (define (solarized! name mode tty colors)
    (hashtable-set! choices name
      (make-palette mode
        (pack (complete (append colors '(#x268bd2 #x2aa198 #x6c71c4 #xb58900 #xd33682 #x859900 #xcb4b16 #xdc322f))))
        tty (vector 0 32 36 61 136 125 106 166 160 32 36 (if (= mode 1) 240 244) 32) (if (= mode 1) '(240 230) '(244 234)))))
  ;; Select the nearest xterm cube or grayscale entry for an RGB color.
  (define (indexed-color c)
    (define (square x) (* x x))
    (define (component i)
      (let ((j (vector-ref '#(65536 256 1) i))) (modulo (div c j) 256)))
    (let loop ((k 16) (best 0) (dist 200000))
      (if (= k 256) best
          (let* ((cube (- k 16))
                 (intensity (lambda (d)
                              (if (>= k 232) (+ 8 (* 10 (- k 232)))
                                  (vector-ref '#(0 95 135 175 215 255) (modulo (div cube d) 6)))))
                 (next (+ (square (- (component 0) (intensity 36)))
                          (square (- (component 1) (intensity 6)))
                          (square (- (component 2) (intensity 1))))))
            (if (< next dist) (loop (+ 1 k) k next) (loop (+ 1 k) best dist))))))
  (define (rgb-palette mode rgb paper?)
    (let* ((idx (map indexed-color rgb))
           (tty (list->vector (cons 0 (map (lambda (i) (list-ref idx i)) '(10 7 4 8 9 6)))))
           (accents (list->vector (cons 0 (list-tail idx 11)))))
      (make-palette mode (pack rgb) tty accents (and paper? (list-head idx 2)))))
  (define (install-rgb! rows paper?)
    (for-each (lambda (row)
                (hashtable-set! choices (car row) (rgb-palette (cadr row) (complete (cddr row)) paper?)))
              rows))
  (define initialized
    (begin
      (hashtable-set! choices 'system (make-palette 0 (make-bytevector (* 4 (length slots)) 0)
        '#(0 5 2 8 3 6 1) '#(0 33 37 135 172 169 70 99 167 6 37 7 33) #f))
      (for-each install-lacold! lacold-themes)
      ;; Indexed Lacold inherits the terminal background as in older profiles.
      (install-rgb! modern-lacold-themes #f)
      (install-rgb! catppuccin-themes #t)
      (install-rgb! additional-themes #t)
      (solarized! 'solarized-light 1 '#(0 100 30 245 166 32 160)
        '(#x657b83 #xfdf6e3 #x586e75 #xb7d9ed #x93a1a1 #x93a1a1 #xdc322f
          #x2aa198 #xcb4b16 #x268bd2 #x859900))
      (solarized! 'solarized-dark 2 '#(0 106 36 244 166 32 160)
        '(#x839496 #x002b36 #x93a1a1 #x145472 #x586e75 #x586e75 #xdc322f
          #x2aa198 #xcb4b16 #x268bd2 #x859900))))
  (define (canonical name)
    (case name
      ((light ia-light lacold-light) 'lacold-blue-light)
      ((dark ia-dark lacold-dark) 'lacold-blue-dark)
      ((solarized) 'solarized-light)
      (else name)))
  (define (lookup name)
    (or (hashtable-ref choices (resolve (canonical name)) #f)
        (cond ((assq name (runtime-ref 'user-themes)) => cdr) (else #f))))
  (define (current-theme)
    (let ((name (canonical (vector-ref (display-options) 0))))
      (if (lookup name) name 'lacold-rainbow-light)))
  (define (active) (lookup (current-theme)))
  (define (theme-appearance) (palette-appearance (active)))
  (define (theme-rgb) (palette-rgb (active)))
  (define (theme-tty) (palette-tty (active)))
  (define (theme-accents) (palette-accents (active)))
  (define (theme-paper?) (palette-paper (active)))
  (define (define-theme! name parent overrides)
    (define (read-color value)
      (let ((n (if (and (string? value) (= (string-length value) 7)
                        (char=? (string-ref value 0) #\#)
                        (for-all (lambda (c) (or (char<=? #\0 c #\9)
                                                 (char<=? #\a (char-downcase c) #\f)))
                                 (cdr (string->list value))))
                   (string->number (substring value 1 7) 16) value)))
        (unless (and (fixnum? n) (<= 0 n #xffffff)) (error 'define-theme! "Invalid RGB" value))
        n))
    (define base (lookup parent))
    (unless (and (symbol? name) (not (eq? name 'default))
                 (<= 1 (bytevector-length (string->utf8 (symbol->string name))) 120)
                 (for-all (lambda (c) (or (char-alphabetic? c) (char-numeric? c) (memv c '(#\- #\_))))
                          (string->list (symbol->string name)))
                 (not (hashtable-contains? choices (canonical name)))
                 (not (assq name automatic)) (not (assq parent automatic))
                 base (not (eq? parent 'system)) (not (eq? name parent))
                 (list? overrides) (for-all (lambda (r) (and (pair? r) (memq (car r) slots))) overrides))
      (error 'define-theme! "Expected a new name, a color theme and a list of slot/color pairs"))
    (let ((rgb (map (lambda (slot i)
                       (cond ((assq slot overrides) => (lambda (row) (read-color (cdr row))))
                             (else (bytevector-u32-native-ref (palette-rgb base) (* 4 i)))))
                     slots (iota (length slots)))))
      (scope-binding! 'user-themes #f name
        (cons name (rgb-palette (palette-appearance base) rgb #t)))
      name))
  (define (decode text)
    (and text (<= (string-length text) 128)
         (let trim ((a 0) (b (string-length text)))
           (cond ((= a b) #f)
                 ((char-whitespace? (string-ref text a)) (trim (+ a 1) b))
                 ((char-whitespace? (string-ref text (- b 1))) (trim a (- b 1)))
                 (else
                  (let ((name (canonical (string->symbol (substring text a b)))))
                    (and (lookup name) name)))))))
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
    (define default (canonical (or fallback (profile-theme))))
    (define raw-path (and (pair? state) (car state)))
    ;; #f retains editor-display!'s theme when there is no saved choice.
    (unless (and (lookup default) (<= (length state) 1)
                 (or (not raw-path)
                     (and (string? raw-path) (path-absolute? raw-path)
                          (not (memv #\nul (string->list raw-path)))
                          (equal? (path-last raw-path) "theme.local"))))
      (error 'editor-theme! "Expected a theme name and optional absolute theme.local path"))
    (let* ((path (and raw-path (string->immutable-string raw-path)))
           (forced (decode (getenv "CONFIG_THEME")))
           (previous (and path (not forced) (guard (c (else 'invalid)) (load-preference path))))
           (stored (and (string? previous) (if (string=? previous "default\n") default (decode previous)))))
      (when (standalone-profile?) (runtime-set! 'theme-fallback default))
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

  (define (paired name)
    (let* ((s (symbol->string name)) (n (string-length s))
           (other (cond ((and (> n 6) (string=? (substring s (- n 6) n) "-light"))
                         (string-append (substring s 0 (- n 6)) "-dark"))
                        ((and (> n 5) (string=? (substring s (- n 5) n) "-dark"))
                         (string-append (substring s 0 (- n 5)) "-light"))
                        (else #f))))
      (cond ((eq? name 'system) 'lacold-rainbow-dark)
            ((eq? name 'catppuccin-latte) 'catppuccin-mocha)
            ((eq? name 'catppuccin-mocha) 'catppuccin-latte)
            ((and other (lookup (string->symbol other))) (string->symbol other))
            (else (error 'theme "No paired light/dark theme" name)))))
  (define (choose-theme! ctx op)
    (define current (current-theme))
    (define names (theme-names))
    (define labels (list->vector (map symbol->string names)))
    (define (search) (orderless-filter (map cons (vector->list labels) names)))
    (define (load-choice)
      (define initial (- (length names) (length (memq current names))))
      (define (highlight name)
        (let ((next (or name current)))
          (and (not (eq? next (current-theme)))
               (begin (set-display-option! 0 next) #t))))
      ;; Restore the original theme identifier, including Auto. The
      ;; existing save path then commits the accepted choice once.
      (dynamic-wind
        void
        (lambda ()
          (ctx 'pick "Load theme" (search) (make-pick-preview initial highlight)))
        (lambda () (highlight current))))
    (define choice
      (cond ((solarized? op) op)
            ((eq? op 'auto-theme)
             (cond ((find (lambda (row) (memq current row)) automatic) => car)
                   (else 'lacold-rainbow-auto)))
            ((eq? op 'reset-theme)
             (let ((fallback (runtime-ref 'theme-fallback)))
               (if (lookup fallback) (canonical fallback) 'system)))
            ((eq? op 'load-theme) (load-choice))
            ((eq? op 'preview-theme) (ctx 'pick "Preview theme" (search)))
            ((eq? op 'theme)
             (list-ref names (ctx 'choose "Theme" labels (- (length names) (length (memq current names))))))
            (else (paired (resolve current)))))
    (let* ((writer (theme-writer))
           (status (cond ((eq? op 'preview-theme) " (preview)")
                         (writer (writer (if (eq? op 'reset-theme) 'default choice)))
                         (else ""))))
      ;; A conflicting preference file must leave the current display intact.
      (set-display-option! 0 choice)
      (format "Theme ~a~a" choice status))))
