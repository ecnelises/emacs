;; SPDX-License-Identifier: GPL-3.0-or-later
;; A change owns the old drafts for exactly the slots it changed.
;; Switches, point movement and unrelated edits must not consume history.
(library (cf edit-history)
  (export make-history history-record! history-close! history-cleanup! history-token
          history-step! history-neighbor history-live? history-entry history-change)
  (import (chezscheme))

  ;; An entry is (slot draft . mark). The caller transfers ownership
  ;; of the draft to the journal. The journal never copies a native handle.
  (define (history-entry slot draft mark) (cons* slot draft mark))
  (define-record-type change (fields token owner entries))
  (define-record-type (journal make-history journal?)
    (fields release (mutable past) (mutable future))
    (protocol (lambda (new) (lambda (release) (new release '() '())))))
  (define (changes h backward?) (if backward? (journal-past h) (journal-future h)))
  (define (set-changes! h backward? changes)
    (if backward? (journal-past-set! h changes) (journal-future-set! h changes)))
  (define (history-token h)
    (let ((past (journal-past h))) (and (pair? past) (change-token (car past)))))
  (define (discard! h group)
    (for-each (lambda (entry) ((journal-release h) (cadr entry))) (change-entries group)))
  (define (history-cleanup! h)
    (for-each (lambda (g) (discard! h g)) (append (journal-past h) (journal-future h)))
    (journal-past-set! h '())
    (journal-future-set! h '()))
  (define (history-live? h slot)
    (or (history-neighbor h #t slot) (history-neighbor h #f slot)))
  (define (history-neighbor h backward? slot)
    (exists (lambda (g) (let ((e (assv slot (change-entries g)))) (and e (cadr e))))
            (changes h backward?)))
  ;; A new branch invalidates only affected redo paths. Once a joint
  ;; change is invalidated, later redos in ALL its slots depend on it.
  (define (invalidate! h entries)
    (unless (null? (journal-future h))
      (let ((stale (make-eqv-hashtable)))
        (define (mark! e) (hashtable-set! stale (car e) #t))
        (for-each mark! entries)
        (let loop ((xs (journal-future h)) (keep '()))
          (cond
            ((null? xs) (journal-future-set! h (reverse keep)))
            ((exists (lambda (e) (hashtable-contains? stale (car e))) (change-entries (car xs)))
             (for-each mark! (change-entries (car xs)))
             (discard! h (car xs))
             (loop (cdr xs) keep))
            (else (loop (cdr xs) (cons (car xs) keep))))))))
  ;; Keep 64 groups per buffer, at most 512 across the workspace. If
  ;; evicting a joint edit at one boundary truncate all its older paths.
  (define (trim! h)
    (let ((past (journal-past h)))
      (when (> (length past) 64)
        (let ((counts (make-eqv-hashtable)))
          (define (seen e) (hashtable-ref counts (car e) 0))
          (let loop ((xs past) (prev #f) (n 0))
            (unless (null? xs)
              (let* ((g (car xs)) (entries (change-entries g)))
                (cond
                  ((= n 512)
                   (set-cdr! prev '())
                   (for-each (lambda (g) (discard! h g)) xs))
                  ((exists (lambda (e) (>= (seen e) 64)) entries)
                   (for-each (lambda (e) (hashtable-set! counts (car e) 64)) entries)
                   (set-cdr! prev (cdr xs))
                   (discard! h g)
                   (loop (cdr xs) prev n))
                  (else
                   (for-each (lambda (e) (hashtable-set! counts (car e) (+ 1 (seen e)))) entries)
                   (loop (cdr xs) xs (+ n 1)))))))))))
  (define (history-record! h owner entries)
    (unless (null? entries)
      (invalidate! h entries)
      (journal-past-set! h (cons (make-change (gensym) owner entries) (journal-past h)))
      (trim! h)))
  ;; Explicit workspace undo and guarded page undo select the latest
  ;; transaction. Buffer undo may skip unrelated transactions, never a
  ;; more recent change to any other participant.
  (define (history-change h backward? slot label)
    (let ((op (if backward? 'undo 'redo)))
      (let loop ((xs (changes h backward?)) (seen '()))
        (when (null? xs) (error 'native (if backward? "nothing to undo" "nothing to redo")))
        (let* ((g (car xs)) (entries (change-entries g)))
          (if (or (not slot) (eqv? slot (change-owner g)) (assv slot entries))
              (let ((blocked (find (lambda (e) (memv (car e) seen)) entries)))
                (when blocked
                  (error op (format "Grouped edit. ~a the change in ~a first"
                                    (if backward? "Undo" "Redo") (label (car blocked)))))
                g)
              (loop (cdr xs) (fold-left (lambda (seen e) (cons (car e) seen)) seen entries)))))))
  (define (history-step! h backward? group restore)
    (let* ((entries (restore (change-entries group)))
           (inverse (make-change (change-token group) (change-owner group) entries)))
      (set-changes! h backward? (remq group (changes h backward?)))
      (set-changes! h (not backward?) (cons inverse (changes h (not backward?))))
      (discard! h group)))
  ;; Closing drops only the closed buffer's references. A surviving
  ;; participant can still undo or redo the remainder of a joint edit.
  (define (history-close! h slot)
    (define (remap i) (and i (not (= i slot)) (if (> i slot) (- i 1) i)))
    (define (project g)
      (let* ((entries (change-entries g)) (lost (assv slot entries))
             (next (map (lambda (e) (cons (remap (car e)) (cdr e)))
                        (if lost (remq lost entries) entries))))
        (when lost ((journal-release h) (cadr lost)))
        (and (pair? next) (make-change (change-token g) (remap (change-owner g)) next))))
    (journal-past-set! h (filter values (map project (journal-past h))))
    (journal-future-set! h (filter values (map project (journal-future h)))))
)
