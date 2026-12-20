;; SPDX-License-Identifier: GPL-3.0-or-later
;; Shared local traversal for the file picker, directory browser and
;; project searches. The picker carries typed targets, never parsed labels.
(library (cf navigator)
  (export project-root walk-project prefix? project-file browse-directory known-projects make-sidebar
          regular-file-stamp check-buffer-path!)
  (import (chezscheme) (cf orderless) (cf files) (cf recovery))

  (define info (foreign-procedure "cf_path_info" (string u8*) int))

  ;; Includes device, inode, size and change times. A missing path is valid
  ;; for a destination or a tracked deletion. Never treat a link as missing.
  (define (regular-file-stamp path)
    (define read-stamp (foreign-procedure "cf_file_stamp" (string u8*) int))
    (define bytes (make-bytevector 56))
    (case (read-stamp path bytes)
      ((1) bytes) ((0) #f)
      (else (error 'file "Expected a regular file without symlinks"))))

  (define (check-buffer-path! ctx path closed? expected)
    (define alias? (foreign-procedure "cf_file_alias" (string u8*) int))
    ;; Also guard case aliases on common macOS volumes and missing paths
    ;; already visited by the editor. A copy reads saved bytes only.
    (do ((i 0 (+ i 1))) ((= i (ctx 'count)))
      (when (and (or closed? (ctx 'dirty? i))
                 (let ((visited (ctx 'buffer-path i)))
                   (or (and expected (positive? (alias? visited expected)))
                       (string-ci=? (string-normalize-nfc path)
                                    (string-normalize-nfc (absolute-path visited))))))
        (error 'file (if closed? "Path is already open. Close the buffer first"
                         "Save changes to this file first")))))

  (define (project-root dir)
    (let loop ((d dir))
      (cond ((or (file-exists? (path-build d ".chez-project"))
                 (file-exists? (path-build d ".git"))) (values d #t))
            ((equal? (path-parent d) d) (values dir #f))
            (else (loop (path-parent d))))))

  (define (prefix? prefix s)
    (let ((n (string-length prefix)))
      (and (<= n (string-length s)) (equal? prefix (substring s 0 n)))))

  ;; Every project operation visits live buffers first and traverses the
  ;; same files on disk. Open buffers keep their identity and unsaved text.
  (define (walk-project workspace root recursive? visit skip! check!)
    (define prefix (if (equal? root "/") "/" (string-append root "/")))
    (define open (make-hashtable string-hash string=?))
    (define (offer path slot)
      (visit path slot (substring path (string-length prefix) (string-length path))))
    (define scratch (make-bytevector 24))
    (define (walk-dir d)
      (let ((files (guard (c (else (skip!) '())) (directory-list d))))
        (for-each
          (lambda (name)
            (check!)
            (unless (prefix? "." name)
              (let ((p (path-build d name)))
                (case (info p scratch)
                  ((1) (unless (hashtable-contains? open p) (offer p #f)))
                  ((2) (when (and recursive?
                                  (not (member name '("out" "build" "target" "node_modules" "vendor")))
                                  (not (file-exists? (path-build p ".git"))))
                         (walk-dir p)))
                  ((-1) (skip!))))))
          (list-sort string<? files))))
    (for-each
      (lambda (i)
        (unless (workspace 'untitled? i)
          (check!)
          (let ((p (guard (c (else (skip!) #f)) (absolute-path (workspace 'path i)))))
            (when (and p (prefix? prefix p) (or recursive? (equal? root (path-parent p))))
              (hashtable-set! open p i)
              (offer p i)))))
      (iota (workspace 'count)))
    (walk-dir root))

  ;; Derive history from the same private recent-file list. No projects
  ;; database, startup crawl, or reading source files to fill a menu.
  (define (known-projects paths)
    (let loop ((rest paths) (seen '()) (dirs '()) (n 0))
      (if (or (null? rest) (= n 8)) (reverse seen)
          (let ((dir (path-parent (car rest))))
            (if (or (member dir dirs) (not (file-directory? dir)))
                (loop (cdr rest) seen dirs n)
                (let-values (((root found?) (project-root dir)))
                  (if (and found? (not (member root seen)))
                      (loop (cdr rest) (cons root seen) (cons dir dirs) (+ n 1))
                      (loop (cdr rest) seen (cons dir dirs) n))))))))

  (define (project-file workspace pick root recursive?)
    (define rows '())
    (define n 0)
    (define partial? #f)
    (define deadline (+ (milliseconds) 1500))
    (call/cc
      (lambda (stop)
        (walk-project workspace root recursive?
          (lambda (p slot name)
            (set! rows (cons (cons name (or slot p)) rows))
            (set! n (+ n 1)))
          (lambda () (set! partial? #t))
          (lambda ()
            (when (or (>= n 100000) (>= (milliseconds) deadline))
              (set! partial? #t) (stop #f))))))
    (when (null? rows) (error 'project "No files available"))
    (pick (if partial? "Files (partial)" "Files") (path-filter (reverse rows))))

  (define-record-type node (fields name path dir? size time))
  (define (listing dir hidden?)
    (define bytes (make-bytevector 24))
    (define (field i) (bytevector-s64-native-ref bytes i))
    (filter values (map
      (lambda (name)
        (and (or hidden? (not (prefix? "." name)))
             (let* ((p (path-build dir name)) (kind (info p bytes)))
               (and (> kind 0)
                    (make-node name p (= kind 2) (field 0)
                               (+ (* (field 8) 1000000000) (field 16)))))))
      (directory-list dir))))

  (define (by order)
    (define (ext node) (or (path-extension (node-name node)) ""))
    (lambda (a b)
      (cond ((not (eq? (node-dir? a) (node-dir? b))) (node-dir? a))
            ((and (eq? order 'newest) (not (= (node-time a) (node-time b))))
             (> (node-time a) (node-time b)))
            ((and (eq? order 'largest) (not (= (node-size a) (node-size b))))
             (> (node-size a) (node-size b)))
            ((and (eq? order 'extension) (not (string-ci=? (ext a) (ext b))))
             (string-ci<? (ext a) (ext b)))
            ((string-ci=? (node-name a) (node-name b)) (string<? (node-name a) (node-name b)))
            (else (string-ci<? (node-name a) (node-name b))))))

  ;; Keep a read-only snapshot of the directory until an explicit
  ;; navigation or refresh. Never rescan a directory during redisplay.
  (define (make-sidebar current-dir pick visit)
    (define dir #f)
    (define items '())
    (define labels #f)
    (define (scan! path)
      (unless (and (file-directory? path) (not (file-symbolic-link? path)))
        (error 'sidebar "Directory no longer available"))
      (let* ((nodes (list-sort (by 'name) (listing path #f)))
             (count (length nodes))
             (rows (cons (cons "../" (cons #t (path-parent path)))
                     (map (lambda (n)
                            (cons (string-append (node-name n) (if (node-dir? n) "/" ""))
                                  (cons (node-dir? n) (node-path n)))) nodes))))
        (set! dir path)
        (set! items rows)
        (set! labels (map car (list-head rows (min 256 (length rows)))))
        (format "Files ~a   ~a entries   C-; j find   C-; r refresh" (path-last dir) count)))
    (define (open! item)
      (if (car item) (scan! (cdr item)) (visit (cdr item))))
    (lambda (op . args)
      (case op
        ((sidebar-lines) labels)
        ((sidebar-select)
         (when labels (open! (cdr (list-ref items (car args))))))
        ((sidebar-refresh) (scan! (or dir (current-dir))))
        ((sidebar-find)
         (unless dir (scan! (current-dir)))
         (open! (pick (string-append "Files " dir) (orderless-filter items))))
        ((sidebar)
         (if dir (begin (set! dir #f) (set! labels #f) (set! items '()) "Sidebar closed")
             (scan! (current-dir)))))))

  (define (browse-directory pick start)
    (define (modified node)
      (let ((d (time-utc->date (make-time 'time-utc 0 (div (node-time node) 1000000000)))))
        (format "~4,'0d-~2,'0d-~2,'0d ~2,'0d:~2,'0d"
                (date-year d) (date-month d) (date-day d) (date-hour d) (date-minute d))))
    (define (row node details?)
      (let ((label (string-append (node-name node) (if (node-dir? node) "/" ""))))
        (cons (if details?
                  (format "~a    ~a   ~a" label
                          (if (node-dir? node) "dir" (format "~a B" (node-size node)))
                          (modified node))
                  label) node)))
    (let loop ((dir start) (hidden? #t) (details? #f) (order 'name))
      (unless (and (file-directory? dir) (not (file-symbolic-link? dir)))
        (error 'directory "Directory no longer available"))
      (let* ((entries (list-sort (by order) (listing dir hidden?)))
             (items (append (if (equal? dir (path-parent dir)) '() '(("../" . parent)))
                            (list (cons (format "@ Options  ~a  ~a" order (if hidden? "all" "visible")) 'options))
                            (map (lambda (item) (row item details?)) entries)))
             (item (pick (string-append "Directory " dir) (orderless-filter items))))
        (case item
          ((parent) (loop (path-parent dir) hidden? details? order))
          ((options)
           (let ((action (pick "Directory options"
                          (orderless-filter
                            '(("Sort by name" . name) ("Newest first" . newest)
                              ("Largest first" . largest) ("Sort by extension" . extension)
                              ("Toggle details" . details) ("Toggle hidden" . hidden)
                              ("Refresh" . refresh))))))
             (loop dir (if (eq? action 'hidden) (not hidden?) hidden?)
                       (if (eq? action 'details) (not details?) details?)
                       (if (memq action '(name newest largest extension)) action order))))
          (else (if (node-dir? item)
                    (loop (node-path item) hidden? details? order)
                    (node-path item)))))))
)
