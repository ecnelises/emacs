;; SPDX-License-Identifier: GPL-3.0-or-later
;; Emit one edit against original scalar positions. User edits and repeat
;; completion share the same validation and preservation rules.
(library (cf org-properties)
  (export org-drawer-edit org-property-edit org-property-values)
  (import (chezscheme) (cf org-outline) (cf orderless))

  (define (trim s) (trim-right (trim-left s)))
  (define (indent s) (substring s 0 (skip-space s 0)))
  (define (additive? key) (char=? (string-ref key (- (string-length key) 1)) #\+))
  (define (valid-name? key)
    ;; Keep language-specific header arguments such as :header-args:scheme:.
    (let ((name (if (starts? key "HEADER-ARGS:") (substring key 12 (string-length key)) key)))
      (and (not (member key '("END" "PROPERTIES" "LOGBOOK")))
           (not (member name '("" "+")))
           (for-all (lambda (c)
                      (not (or (char-whitespace? c) (char=? c #\:)
                               (memq (char-general-category c) '(Cc Cf Zl Zp)))))
                    (string->list name)))))

  ;; An entry knows exactly which part to replace, excluding existing
  ;; indentation, spelling of the key, separators and trailing whitespace.
  (define-record-type entry (fields index start end separator))
  (define (read-drawer rows at)
    (define seen (make-hashtable string-hash string=?))
    (define (bad) (error 'org "Malformed property drawer"))
    (let loop ((i (+ at 1)) (out '()))
      (when (>= i (vector-length rows)) (bad))
      (let* ((s (row-body (vector-ref rows i))) (n (string-length s))
             (a (skip-space s 0)))
        (if (string-ci=? (trim s) ":END:") (values i (reverse out))
            (let* ((b (let scan ((j a))
                        (if (or (= j n) (memv (string-ref s j) '(#\space #\tab)))
                            (- j 1) (scan (+ j 1)))))
                   (key (and (> b a) (char=? (string-ref s a) #\:) (char=? (string-ref s b) #\:)
                             (string-upcase (substring s (+ a 1) b))))
                   (v (skip-space s (+ b 1))))
              (unless (and key (valid-name? key)) (bad))
              ;; Repeated additive keys are legal. Leave them verbatim.
              (if (additive? key) (loop (+ i 1) out)
                  (let* ((end (max v (string-length (trim-right s))))
                         (item (make-entry i v end (if (= v (+ b 1)) " " ""))))
                    (when (hashtable-contains? seen key)
                      (error 'org (format "Duplicate ~a property" key)))
                    (hashtable-set! seen key #t)
                    (loop (+ i 1) (cons (cons key item) out)))))))))

  ;; Read-only callers use exactly the key and value boundaries used by
  ;; edits. A malformed drawer in one entry need not hide an entire file.
  (define (org-property-values rows previous)
    (let ((at (+ previous 1)))
      (if (and (< at (vector-length rows)) (row-properties? (vector-ref rows at)))
          (guard (e (else '()))
            (let-values (((end entries) (read-drawer rows at)))
              (map (lambda (pair)
                     (let* ((item (cdr pair)) (line (row-body (vector-ref rows (entry-index item)))))
                       (cons (car pair) (substring line (entry-start item) (entry-end item)))))
                   entries)))
          '())))

  (define (org-drawer-edit rows previous choose)
    (define first (+ previous 1))
    (define (row i) (vector-ref rows i))
    (define (pos i) (org-pos rows i))
    (define (body i) (row-body (row i)))
    (define (end i) (+ (pos i) (string-length (body i))))
    (define (eol i) (if (equal? (row-eol (row i)) "") (org-newline rows) (row-eol (row i))))
    (define-values (last entries)
      (if (and (< first (vector-length rows)) (row-properties? (row first)))
          (read-drawer rows first) (values #f '())))
    ;; A second or displaced drawer must never silently become shadowed.
    ;; Stop at the first child. Block contents do not start real drawers.
    (let loop ((i (if last (+ last 1) first)))
      (when (and (< i (vector-length rows)) (zero? (row-level (row i))))
        (when (or (row-properties? (row i))
                  (and (= i first) (not (row-literal? (row i)))
                       (starts? (string-upcase (trim (body i))) ":PROPERTIES")))
          (error 'org "Misplaced or malformed property drawer"))
        (loop (+ i 1))))
    (let*-values (((key value) (choose (map car entries)))
                  ((pair) (assoc key entries)) ((item) (and pair (cdr pair))))
      (cond
        ((not value)
         (unless item (error 'org "Missing property"))
         (cond ((= last (+ first 2))
                ;; Preserve the presence or absence of the last newline.
                (vector (if (equal? (row-eol (row last)) "") (end previous) (pos first))
                        (pos (+ last 1)) ""))
               (else (let ((i (entry-index item))) (vector (pos i) (pos (+ i 1)) "")))))
        (item
         (let ((at (pos (entry-index item))))
           (vector (+ at (entry-start item)) (+ at (entry-end item))
                   (string-append (entry-separator item) value))))
        (else
         (let ((line (string-append ":" key ": " value)))
           (if last
               (vector (pos last) (pos last)
                       (string-append (indent (body (- last 1))) line (eol (- last 1))))
               (let ((sep (string-append (eol previous) (indent (body previous)))))
                 (vector (end previous) (end previous)
                         (string-append sep ":PROPERTIES:" sep line sep ":END:")))))))))

  ;; A new short key like ID must not silently select CUSTOM_ID. Prefer
  ;; the literal input, then offer matching existing keys by arrow key.
  (define (completion names delete?)
    (define items (map (lambda (name) (cons name name)) names))
    (if delete? (orderless-filter items)
        (lambda (query)
          (define key (string-upcase (trim query)))
          (define match? (orderless-matcher query))
          (define choices
            (cond ((equal? key "") (if (null? items) '(("Type a property name" . "")) items))
                  (else
                   (let ((label (if (member key names) key (string-append "Add " key))))
                     (cons (cons label key)
                       (filter (lambda (item) (and (not (equal? key (car item)))
                                                   (match? (string-foldcase (car item))))) items))))))
          ((orderless-filter choices) ""))))

  (define (org-property-edit ctx rows previous delete?)
    (org-drawer-edit rows previous
      (lambda (names)
        (when (and delete? (null? names)) (error 'org "No local properties to delete"))
        (let ((name (ctx 'pick (if delete? "Delete property" "Property") (completion names delete?))))
          (unless (and (valid-name? name) (not (additive? name)))
            (error 'org "Invalid property name"))
          (if delete?
              (begin
                (unless (ctx 'confirm (format "Delete ~a?" name)) (error 'org "Cancelled"))
                (values name #f))
              (let ((value (trim (ctx 'prompt (string-append "Value of " name ": ")))))
                (when (or (equal? value "")
                          (exists (lambda (c) (memq (char-general-category c) '(Cc Zl Zp)))
                                  (string->list value)))
                  (error 'org "Enter a nonempty single-line property value"))
                (values name value)))))))
)
