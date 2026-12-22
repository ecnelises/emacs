;; SPDX-License-Identifier: GPL-3.0-or-later
;; Both agenda views use the same inventory. Prefer live buffers so
;; unsaved changes are included, and leave unopened files off the MRU.
(library (cf org-sources)
  (export for-each-org-source org-sources org-restrict same-restriction? restriction-label restriction-bounds)
  (import (chezscheme) (cf files) (cf org-outline) (only (cf runtime) buffer-value)
          (only (cf recovery) content-id))

  (define (org-file? name)
    (let ((n (string-length name)))
      (and (> n 4) (not (memv (string-ref name 0) '(#\. #\#)))
           (string-ci=? (substring name (- n 4) n) ".org"))))
  (define (expand-home s)
    (if (starts? s "~/") (path-build (getenv "HOME") (substring s 2 (string-length s))) s))

  ;; Keep the path passed to the workspace for live buffers. Use absolute
  ;; paths for deduplication and for the user's remembered choices.
  (define (org-sources ctx files)
    (define seen (make-hashtable string-hash string=?))
    (define names '())
    (define paths
      (buffer-value 'org-agenda-files
        (if (pair? files) files
            (list (or (buffer-value 'org-default-notes-file #f) "~/inbox.org") "~/org"))))
    (define (add path i)
      (let ((name (if (and i (or (ssh-path? path) (ctx 'untitled? i))) path (absolute-path path))))
        (unless (hashtable-contains? seen name)
          (hashtable-set! seen name (cons (if i path name) i))
          (set! names (cons name names)))))
    (unless (and (list? paths) (for-all (lambda (p) (and (string? p) (positive? (string-length p)))) paths))
      (error 'org-agenda "Expected a list of Org files or directories"))
    (do ((i 0 (+ i 1))) ((= i (ctx 'count)))
      (when (eq? (ctx 'buffer-mode i) 'org) (add (ctx 'buffer-path i) i)))
    (for-each
      (lambda (file)
        (let ((path (expand-home file)))
          (cond ((file-symbolic-link? path)
                 (when (or (pair? files) (buffer-value 'org-agenda-files #f))
                   (error 'org-agenda "Use the real agenda file path")))
                ((file-directory? path)
                 (for-each
                   (lambda (name)
                     (let ((p (path-build path name)))
                       (when (and (org-file? name) (not (file-symbolic-link? p)) (file-regular? p))
                         (add p #f))))
                   (list-sort string<? (directory-list path))))
                ((file-regular? path) (add path #f)))))
      paths)
    (map (lambda (name) (hashtable-ref seen name (cons name #f)))
         (ctx 'agenda-files (reverse names))))

  ;; Keep the document identity across slot changes and renames. A prefix
  ;; digest lets a subtree grow as tasks are edited without silently moving
  ;; the restriction to a different entry. Region ends track the suffix.
  (define-record-type restriction (fields id label start before tail after))
  (define (same-restriction? x y)
    (and x y (eq? (restriction-id x) (restriction-id y))
         (equal? (restriction-label x) (restriction-label y))
         (eqv? (restriction-start x) (restriction-start y))))
  (define (org-restrict ctx kind)
    (unless (eq? (ctx 'mode) 'org) (error 'org-agenda "Select an Org buffer"))
    (let*-values (((i) (ctx 'slot)) ((id) (ctx 'buffer-id i))
                  ((p m) (ctx 'selection)))
      (define (file) (make-restriction id "file" #f #f #f #f))
      (cond
        ((eq? kind 'file) (file))
        ((> (ctx 'visible-size i) 4194304) (error 'org-agenda "Agenda exceeds 4M characters"))
        ((and (eq? kind 'selection) m (not (= p m)))
         (let* ((s (ctx 'visible i)) (n (string-length s)) (a (min m p)) (b (max m p)))
           (make-restriction id "region" a (content-id (substring s 0 a))
                             (- n b) (content-id (substring s b n)))))
        (else
         (let* ((s (ctx 'visible i)) (rows (org-scan s))
                (heads (org-parents rows (org-row-at rows p))))
           (if (null? heads) (file)
               (let* ((j (car heads)) (a (org-pos rows j))
                      (name (org-heading-name (vector-ref rows j) (org-task-keywords rows))))
                 (make-restriction id "subtree" a (content-id (substring s 0 a)) #f name))))))))
  (define (restricted-source ctx lock)
    (let ((slot (find (lambda (i) (eq? (ctx 'buffer-id i) (restriction-id lock))) (ctx 'buffer-order))))
      (unless (and slot (eq? (ctx 'buffer-mode slot) 'org))
        (error 'org-agenda "Restricted buffer closed. C-c C-x > clears the restriction"))
      (list (cons (ctx 'buffer-path slot) slot))))
  (define (restriction-bounds lock s rows keywords)
    (define n (string-length s))
    (define a (and lock (restriction-start lock)))
    (define (stale) (error 'org-agenda "Restriction changed. C-c C-x > clears it"))
    (cond
      ((not a) (values 0 n))
      ((or (> a n) (not (equal? (content-id (substring s 0 a)) (restriction-before lock)))) (stale))
      ((restriction-tail lock)
       (let ((b (- n (restriction-tail lock))))
         (unless (and (<= a b) (equal? (content-id (substring s b n)) (restriction-after lock))) (stale))
         (values a b)))
      (else
       (let* ((i (org-row-at rows a)) (row (vector-ref rows i)))
         (unless (and (= (row-start row) a) (positive? (row-level row))
                      (equal? (org-heading-name row keywords) (restriction-after lock)))
           (stale))
         (values a (org-pos rows (org-end rows i)))))))

  (define (for-each-org-source ctx files consume . restriction)
    (define size 0)
    (define lock (and (pair? restriction) (car restriction)))
    (define (reserve! n)
      (set! size (+ size n))
      (when (> size 4194304) (error 'org-agenda "Agenda exceeds 4M characters")))
    (for-each
      (lambda (item)
        (let ((file (car item)) (slot (cdr item)))
          (cond (slot (reserve! (ctx 'visible-size slot)) (consume file (ctx 'visible slot) slot))
                ((file-symbolic-link? file) (error 'org-agenda "Use the real agenda file path"))
                (else
                 (let ((s (or (load-source file) (error 'org-agenda "Agenda file disappeared"))))
                   (reserve! (string-length s))
                   (consume file s #f))))))
      (if lock (restricted-source ctx lock) (org-sources ctx files))))
)
