;; SPDX-License-Identifier: GPL-3.0-or-later
;; Text-only math previews, shared by Cocoa and terminals. Leave a
;; fragment intact if it requires layout or a command we don't understand.
(library (cf org-math)
  (export math-preview math-fragment safe-math?)
  (import (chezscheme) (cf org-entities) (only (cf org-outline) find-string))

  (define (math-fragment s start)
    (define n (string-length s))
    (define (at i) (and (< i n) (string-ref s i)))
    (define (dollar? i) (eqv? (at i) #\$))
    (define closer
      (cond ((and (dollar? start) (dollar? (+ start 1))) "$$")
            ((dollar? start) "$")
            ((and (eqv? (at start) #\\) (eqv? (at (+ start 1)) #\()) "\\)")
            ((and (eqv? (at start) #\\) (eqv? (at (+ start 1)) #\[)) "\\]")
            (else #f)))
    (define a (and closer (+ start (string-length closer))))
    (define b (and a (find-string s closer a)))
    (define last (and b (+ b (string-length closer))))
    (and b (<= 1 (- b a) 512)
         (not (and (> start 0) (eqv? (at (- start 1)) #\\)))
         (or (not (equal? "$" closer))
             (and (not (char-whitespace? (at a))) (not (char-whitespace? (at (- b 1))))
                  (not (and (at last) (char-numeric? (at last))))))
         (cons last (substring s a b))))

  ;; This is a closed vocabulary, independent of the much larger entity
  ;; table. Reject TeX's ^^ input rewriting before scanning control words.
  (define (safe-math? s)
    (define words
      '("frac" "dfrac" "tfrac" "binom" "sqrt" "left" "right" "big" "Big"
        "log" "ln" "exp" "lim" "min" "max" "sin" "cos" "tan" "cot" "arcsin" "arccos"
        "arctan" "sinh" "cosh" "tanh" "sec" "csc" "det" "gcd" "sum" "prod" "int" "iint"
        "iiint" "oint" "infty" "partial" "nabla" "Delta" "Gamma" "Theta" "Lambda" "Xi"
        "Pi" "Sigma" "Upsilon" "Phi" "Psi" "Omega" "alpha" "beta" "gamma" "delta" "epsilon"
        "varepsilon" "zeta" "eta" "theta" "vartheta" "iota" "kappa" "lambda" "mu" "nu"
        "xi" "pi" "varpi" "rho" "varrho" "sigma" "varsigma" "tau" "upsilon" "phi" "varphi"
        "chi" "psi" "omega" "ldots" "cdots" "vdots" "ddots" "cdot" "dots" "pm" "mp"
        "times" "div" "le" "ge" "leq" "geq" "neq" "ne" "equiv" "sim" "approx" "simeq"
        "propto" "forall" "exists" "in" "notin" "emptyset" "supset" "supseteq" "subset"
        "subseteq" "cup" "cap" "lor" "land" "neg" "wedge" "vee" "oplus" "otimes" "circ"
        "rightarrow" "leftarrow" "Rightarrow" "Leftarrow" "leftrightarrow" "Leftrightarrow"
        "to" "mapsto" "langle" "rangle" "vert" "Vert" "mid" "parallel" "perp" "angle"
        "hat" "bar" "tilde" "overline" "underline" "vec" "dot" "ddot" "widehat" "mathbf"
        "mathcal" "mathbb" "mathrm" "mathit" "mathsf" "text" "quad" "qquad" "limits"))
    (define n (string-length s))
    (define (at i) (string-ref s i))
    (and (<= 1 n 512) (not (find-string s "^^" 0))
         (let loop ((i 0) (depth 0))
           (cond ((or (< depth 0) (> depth 32)) #f)
                 ((= i n) (zero? depth))
                 ((not (char<=? #\space (at i) #\~)) #f)
                 ((memv (at i) '(#\$ #\# #\% #\& #\~)) #f)
                 ((char=? (at i) #\{) (loop (+ i 1) (+ depth 1)))
                 ((char=? (at i) #\}) (loop (+ i 1) (- depth 1)))
                 ((char=? (at i) #\\)
                  (and (< (+ i 1) n)
                       (if (memv (at (+ i 1)) '(#\, #\; #\! #\: #\space #\| #\{ #\}))
                           (loop (+ i 2) depth)
                           (let end ((j (+ i 1)))
                             (if (and (< j n) (char-alphabetic? (at j))) (end (+ j 1))
                                 (and (member (substring s (+ i 1) j) words) (loop j depth)))))))
                 (else (loop (+ i 1) depth))))))

  (define (math-preview line start)
    (let* ((part (math-fragment line start)) (s (and part (cdr part)))
           (last (and part (car part))) (a 0) (b (and part (string-length s))))
      (define (at i) (string-ref s i))
      (and part
         (call/cc
           (lambda (fail)
             (define i a)
             (define (next!) (when (>= i b) (fail #f))
               (set! i (+ i 1)) (at (- i 1)))
             (define (script arg upper?)
               (define from (if upper? "0123456789+-=()in" "0123456789+-=()aehijklmnoprstuvx"))
               (define to (if upper? "⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻⁼⁽⁾ⁱⁿ" "₀₁₂₃₄₅₆₇₈₉₊₋₌₍₎ₐₑₕᵢⱼₖₗₘₙₒₚᵣₛₜᵤᵥₓ"))
               (list->string
                 (map (lambda (c)
                        (let ((p (find-string from (string c) 0))) (if p (string-ref to p) (fail #f))))
                      (string->list arg))))
             (define (wrap x)
               (if (= (string-length x) 1) x (string-append "(" x ")")))
             (define (command)
               (let ((p i))
                 (let loop ()
                   (when (and (< i b) (char-alphabetic? (at i))) (next!) (loop)))
                 (let ((name (substring s p i)))
                   (cond ((member name '("frac" "dfrac" "tfrac"))
                          (let* ((num (atom)) (den (atom))) (string-append (wrap num) "⁄" (wrap den))))
                         ((equal? name "sqrt") (string-append "√" (wrap (atom))))
                         ((member name '("sin" "cos" "tan" "log" "ln" "lim" "max" "min" "exp")) name)
                         ((member name '("left" "right")) "")
                         ((equal? name "") (let ((c (next!)))
                                             (if (memv c '(#\, #\; #\space)) " " (fail #f))))
                         (else (or (org-entity name) (fail #f)))))))
             (define (atom)
               (let ((c (next!)))
                 (case c
                   ((#\{) (sequence #t))
                   ((#\^ #\_) (script (atom) (eqv? c #\^)))
                   ((#\\) (command))
                   ((#\} #\$ #\% #\# #\&) (fail #f))
                   (else (string c)))))
             (define (sequence group?)
               (let ((out (open-output-string)))
                 (let loop ()
                   (cond ((= i b) (when group? (fail #f)))
                         ((eqv? (at i) #\}) (unless group? (fail #f)) (next!))
                         (else (display (atom) out) (loop))))
                 (get-output-string out)))
             (let ((label (sequence #f)))
               (and (positive? (string-length label)) (cons last label))))))))
)
