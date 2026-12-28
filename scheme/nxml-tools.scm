;; SPDX-License-Identifier: GPL-3.0-or-later
;; Optional structural commands for nxml-mode. Use the whole document
;; for pairing but keep transactions inside the accessible restriction.
(import (chezscheme) (cf extensions) (cf xml-elements))

(define (xml-command! name label run)
  (editor-command! name label
    (lambda (ctx)
      (unless (eq? (ctx 'mode) 'xml) (error 'nxml "Use nxml-mode for XML elements"))
      (let* ((v (current-view)) (sel (view-selection v)) (p (selection-point sel))
             (m (selection-mark sel)) (start (- (ctx 'absolute-point) p))
             (source (if (zero? (view-scope v)) (view-string v) (ctx 'buffer-text (ctx 'slot)))))
        (run ctx v source start p m)))))

(define (read-name ctx title)
  (let ((s (ctx 'prompt title)))
    (unless (xml-name? s) (error 'nxml "Invalid XML element name"))
    s))

(define (visible! v start a b)
  (unless (<= start a b (+ start (view-size v))) (error 'nxml "Widen to include the entire element")))

(define (insert-element wrap?)
  (lambda (ctx v text start p m)
    (unless (eq? wrap? (and m (not (= p m))))
      (error 'nxml (if wrap? "Select XML content first" "Use nxml-wrap-region for a selection")))
    (let ((a (min p (or m p))) (b (max p (or m p))))
      (xml-check-wrap text (+ start a) (+ start b))
      (let* ((name (read-name ctx "Element name: "))
             (open (string-append "<" name ">")) (close (string-append "</" name ">"))
             (k (string-length open)) (tx (make-transaction v)))
        (if wrap?
            (begin (transaction-insert! tx a open) (transaction-insert! tx b close))
            (transaction-insert! tx p (string-append open close)))
        (transaction-select! tx (+ k p) (and wrap? (+ k m)))
        (transaction-commit! tx)
        (format "Inserted <~a>" name)))))

(define (select-element expand?)
  (lambda (ctx v text start p m)
    (let* ((a (min p (or m p))) (b (max p (or m p)))
           (range (xml-selection text (+ start a) (+ start b) expand?)))
      (visible! v start (car range) (cdr range))
      (ctx 'move (- (cdr range) start) (- (car range) start))
      "Selected XML")))

(xml-command! 'nxml-insert-element "Insert an XML element pair" (insert-element #f))
(xml-command! 'nxml-wrap-region "Wrap selected XML content in an element" (insert-element #t))

(xml-command! 'nxml-rename-element "Rename the enclosing XML element"
  (lambda (ctx v text start p m)
    (let ((ranges (xml-name-ranges text (+ start p) (and m (+ start m)))))
      (for-each (lambda (r) (visible! v start (car r) (cdr r))) ranges)
      (let* ((name (read-name ctx "New element name: ")) (size (string-length name))
             (tx (make-transaction v)))
        (define (relocate position)
          (let ((at (+ start position)))
            (let loop ((items ranges) (offset 0))
              (if (null? items) (+ position offset)
                  (let ((a (caar items)) (b (cdar items)))
                    (cond ((< at a) (+ position offset))
                          ((< at b) (+ (- a start) offset (min size (- at a))))
                          (else (loop (cdr items) (+ offset size (- a b))))))))))
        (for-each (lambda (r) (transaction-replace! tx (- (car r) start) (- (cdr r) start) name))
                  ranges)
        (transaction-select! tx (relocate p) (and m (relocate m)))
        (transaction-commit! tx)
        (format "Renamed to <~a>" name)))))

(xml-command! 'nxml-finish-element "Close the innermost open XML element"
  (lambda (ctx v text start p m)
    (when (and m (not (= m p))) (error 'nxml "Clear the selection first"))
    (let ((tag (xml-close-tag text (+ start p))) (tx (make-transaction v)))
      (transaction-insert! tx p tag)
      (transaction-select! tx (+ p (string-length tag)))
      (transaction-commit! tx)
      (string-append "Inserted " tag))))

(xml-command! 'nxml-mark-element "Mark the enclosing XML element" (select-element #f))
(xml-command! 'nxml-expand-region "Grow the selection by XML structure" (select-element #t))
