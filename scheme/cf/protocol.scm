;; SPDX-License-Identifier: GPL-3.0-or-later
;; Unified versioned editor protocol (rev-emacs/1) over JSON-RPC 2.0 lines.
;; Shares the local Unix socket listener with legacy emacsclient requests;
;; requests beginning with '{' are routed here.
(library (cf protocol)
  (export protocol-handle! protocol-state-notification)
  (import (chezscheme) (cf json) (cf files) (cf recovery) (cf syntax) (cf orderless)
          (cf buffer-regexp) (cf hooks) (cf cells) (only (cf source) find-string))

  (define (str? x) (string? x))
  (define (int? x) (and (integer? x) (exact? x)))

  (define (doc-id->string id)
    (cond ((gensym? id) (gensym->unique-string id))
          ((symbol? id) (symbol->string id))
          ((string? id) id)
          (else (number->string id))))

  (define (make-rpc-error code message)
    (vector 'rpc-error code message))
  (define (rpc-error? x)
    (and (vector? x) (= (vector-length x) 3) (eq? (vector-ref x 0) 'rpc-error)))
  (define (fail msg) (raise (make-rpc-error -32000 msg)))
  (define (bad-params msg) (raise (make-rpc-error -32602 msg)))

  (define (error-response id code message)
    (json-write
      (json-object
        "jsonrpc" "2.0"
        "id" (or id 'null)
        "error" (json-object "code" code "message" message))))

  (define (ok-response id result)
    (json-write
      (json-object
        "jsonrpc" "2.0"
        "id" (or id 'null)
        "result" result)))

  (define (has-git-component? p)
    (let loop ((q p))
      (let ((base (path-last q)) (parent (path-parent q)))
        (cond ((string-ci=? base ".git") #t)
              ((equal? q parent) #f)
              (else (loop parent))))))

  (define (validate-local-path raw)
    (unless (and (str? raw) (positive? (string-length raw))
                 (not (memv #\nul (string->list raw)))
                 (not (ssh-path? raw)))
      (bad-params "Invalid path"))
    (unless (path-absolute? raw)
      (bad-params "Expected an absolute local path"))
    (let ((p (absolute-path raw)))
      (when (has-git-component? p) (fail "Refusing access to .git metadata"))
      (when (file-symbolic-link? p) (fail "Refusing symbolic link"))
      (unless (file-regular? p) (fail (string-append "File not found: " raw)))
      p))

  (define (find-slot-by-path workspace path)
    (let ((p (absolute-path path)))
      (find (lambda (i)
              (and (not (workspace 'auxiliary i))
                   (not (workspace 'untitled? i))
                   (not (ssh-path? (workspace 'path i)))
                   (string=? p (absolute-path (workspace 'path i)))))
            (iota (workspace 'count)))))

  (define (resolve-target-slot workspace params)
    (let ((id (field params "id"))
          (path (field params "path")))
      (cond
        ((str? id)
         (let ((slot (find (lambda (i)
                             (and (not (workspace 'auxiliary i))
                                  (string=? id (doc-id->string (workspace 'id i)))))
                           (iota (workspace 'count)))))
           (unless slot (fail "Buffer not found"))
           slot))
        ((str? path)
         (let ((p (validate-local-path path)))
           (or (find-slot-by-path workspace p)
               (workspace 'open p))))
        (else (bad-params "Expected 'id' or 'path'")))))

  (define (move-to-line-col! view line col)
    (when line
      (let* ((count (vector-ref (view 'line-at 0) 1))
             (row (max 1 line))
             (target-col (max 0 (- (or col 1) 1))))
        (if (> row count)
            (view 'seek (view 'size) #f)
            (let* ((range (view 'line-range (- row 1)))
                   (a (vector-ref range 0))
                   (b (vector-ref range 1))
                   (s (view 'read a b)))
              (let loop ((i 0) (x 0))
                (if (or (>= x target-col) (= i (string-length s))
                        (memv (string-ref s i) '(#\newline #\return)))
                    (view 'seek (+ a i) #f)
                    (let-values (((width glyph next) (cell s i x)))
                      (loop next (+ x width))))))))))

  (define (line-of text offset)
    (let ((limit (min offset (string-length text))))
      (let loop ((i 0) (line 1))
        (cond ((>= i limit) line)
              ((char=? (string-ref text i) #\newline) (loop (+ i 1) (+ line 1)))
              (else (loop (+ i 1) line))))))

  (define (slice-lines text start-line end-line)
    (let ((n (string-length text)))
      (let loop ((i 0) (line 1) (from #f))
        (cond ((>= i n)
               (if from (substring text from n) ""))
              ((and (not from) (= line start-line))
               (if (and end-line (= line end-line))
                   (let ((eol (or (find-string text "\n" i) n)))
                     (substring text i (min n (+ eol 1))))
                   (loop (+ i 1) (if (char=? (string-ref text i) #\newline) (+ line 1) line) i)))
              ((char=? (string-ref text i) #\newline)
               (if (and from end-line (= line end-line))
                   (substring text from (+ i 1))
                   (loop (+ i 1) (+ line 1) from)))
              (else (loop (+ i 1) line from))))))

  (define (buffer-info workspace focused slot)
    (let* ((text (workspace 'buffer-text slot))
           (untitled? (workspace 'untitled? slot)))
      (json-object
        "id" (doc-id->string (workspace 'id slot))
        "name" (workspace 'name slot)
        "path" (if untitled? "" (workspace 'path slot))
        "mode" (symbol->string (mode-name (workspace 'mode slot)))
        "dirty" (workspace 'dirty? slot)
        "untitled" untitled?
        "revision" (content-id text)
        "size" (string-length text)
        "focused" (= slot (focused)))))

  (define blocked-rpc-commands
    '("eval-expression" "eval-defun" "eval-last-sexp" "eval-print-last-sexp"
      "eval-region" "eval-buffer" "load-file" "ielm" "run-scheme-script"))

  (define (protocol-handle! workspace view focused navigate daemon list-commands run-command request-text)
    (define req-id #f)
    (define (cur-focused) (view 'slot))
    (guard (c
            ((rpc-error? c)
             (values (error-response req-id (vector-ref c 1) (vector-ref c 2)) #t #f))
            (else
             (let ((msg (if (message-condition? c) (condition-message c) "Protocol error")))
               (values (error-response req-id -32000 msg) #t #f))))
      (let ((msg (guard (c (else (raise (make-rpc-error -32700 "Parse error"))))
                   (json-read request-text))))
        (unless (and (list? msg) (equal? (field msg "jsonrpc") "2.0"))
          (raise (make-rpc-error -32600 "Invalid JSON-RPC 2.0 request")))
        (set! req-id (field msg "id"))
        (let ((method (field msg "method"))
              (params (let ((p (field msg "params")))
                        (cond ((or (not p) (eq? p 'null)) '())
                              ((list? p) p)
                              (else (bad-params "params must be an object"))))))
          (unless (str? method)
            (raise (make-rpc-error -32600 "Missing or invalid method")))
          (cond
            ((string=? method "protocol/hello")
             (values
               (ok-response req-id
                 (json-object
                   "protocol" "rev-emacs/1"
                   "version" 1
                   "capabilities" '#("buffers" "revisions" "edits" "undo" "symbols" "proposals" "save" "attach" "styles" "search" "transport" "predict" "commands" "notifications" "shutdown")
                   "mode" (or daemon "interactive")))
               #t #f))

            ((string=? method "buffer/list")
             (let ((items '()))
               (do ((i 0 (+ i 1))) ((= i (workspace 'count)))
                 (unless (workspace 'auxiliary i)
                   (set! items (cons (buffer-info workspace cur-focused i) items))))
               (values
                 (ok-response req-id (json-object "buffers" (list->vector (reverse items))))
                 #t #f)))

            ((string=? method "buffer/open")
             (let* ((path (validate-local-path (field params "path")))
                    (line (let ((v (field params "line"))) (and (int? v) v)))
                    (col (let ((v (field params "column"))) (and (int? v) v)))
                    (focus? (let ((entry (assoc "focus" params)))
                              (or (not entry) (not (eq? #f (cdr entry))))))
                    (slot (or (find-slot-by-path workspace path) (workspace 'open path))))
               (when focus?
                 (navigate 'select slot)
                 (move-to-line-col! view line col))
               (let ((text (workspace 'buffer-text slot)))
                 (values
                   (ok-response req-id
                     (json-object
                       "id" (doc-id->string (workspace 'id slot))
                       "name" (workspace 'name slot)
                       "path" (workspace 'path slot)
                       "revision" (content-id text)
                       "size" (string-length text)))
                   #t (and focus? 'client-open)))))

            ((string=? method "buffer/read")
             (let* ((slot (resolve-target-slot workspace params))
                    (text (workspace 'buffer-text slot))
                    (size (string-length text))
                    (untitled? (workspace 'untitled? slot))
                    (start-line (let ((v (field params "start_line"))) (and (int? v) v)))
                    (end-line (let ((v (field params "end_line"))) (and (int? v) v)))
                    (start-off (let ((v (field params "start"))) (and (int? v) v)))
                    (end-off (let ((v (field params "end"))) (and (int? v) v)))
                    (slice (cond
                             (start-line
                              (when (< start-line 1) (bad-params "start_line must be >= 1"))
                              (when (and end-line (< end-line start-line))
                                (bad-params "end_line must be >= start_line"))
                              (slice-lines text start-line end-line))
                             ((or start-off end-off)
                              (let ((a (max 0 (min size (or start-off 0))))
                                    (b (max 0 (min size (or end-off size)))))
                                (when (> a b) (bad-params "start must be <= end"))
                                (substring text a b)))
                             (else text))))
               (values
                 (ok-response req-id
                   (json-object
                     "id" (doc-id->string (workspace 'id slot))
                     "name" (workspace 'name slot)
                     "path" (if untitled? "" (workspace 'path slot))
                     "mode" (symbol->string (mode-name (workspace 'mode slot)))
                     "dirty" (workspace 'dirty? slot)
                     "revision" (content-id text)
                     "size" size
                     "text" slice))
                 #t #f)))

            ((string=? method "buffer/edit")
             (let ((raw-files (field params "files")))
               (unless (and (vector? raw-files) (<= 1 (vector-length raw-files) 128))
                 (bad-params "files must be an array of 1 to 128 file edit specs"))
               (let ((seen '())
                     (plans '())
                     (slots '())
                     (paths '())
                     (applied 0))
                 ;; Pre-flight validation for every file before mutating anything.
                 (vector-for-each
                   (lambda (entry)
                     (unless (list? entry) (bad-params "Each file entry must be an object"))
                     (let ((path (validate-local-path (field entry "path")))
                           (expected-rev (field entry "expected_revision"))
                           (raw-edits (field entry "edits")))
                       (when (member path seen) (fail (string-append "Duplicate file: " path)))
                       (set! seen (cons path seen))
                       (unless (or (not expected-rev) (eq? expected-rev 'null) (str? expected-rev))
                         (bad-params "expected_revision must be a string or null"))
                       (unless (and (vector? raw-edits) (<= 1 (vector-length raw-edits) 4096))
                         (bad-params "edits must be a non-empty array"))
                       (let* ((slot (or (find-slot-by-path workspace path) (workspace 'open path)))
                              (current (workspace 'buffer-text slot))
                              (actual-rev (content-id current))
                              (size (string-length current)))
                         (when (and (str? expected-rev) (not (equal? expected-rev actual-rev)))
                           (fail (format "Revision mismatch for ~a: expected ~a, got ~a"
                                         path expected-rev actual-rev)))
                         (let* ((parsed
                                  (map (lambda (e)
                                         (unless (list? e) (bad-params "Each edit must be an object"))
                                         (let ((a (field e "start"))
                                               (b (field e "end"))
                                               (txt (field e "text")))
                                           (unless (and (int? a) (int? b) (<= 0 a b size)
                                                        (str? txt)
                                                        (not (memv #\nul (string->list txt))))
                                             (bad-params "Invalid edit range or text"))
                                           (vector a b txt)))
                                       (vector->list raw-edits)))
                                ;; Ascending order required by apply-peers / cf_text_replace.
                                (sorted
                                  (list-sort (lambda (x y)
                                               (let ((ax (vector-ref x 0)) (ay (vector-ref y 0)))
                                                 (if (= ax ay) (< (vector-ref x 1) (vector-ref y 1))
                                                     (< ax ay))))
                                             parsed)))
                           (let check ((xs sorted) (prev-end 0))
                             (unless (null? xs)
                               (let ((e (car xs)))
                                 (when (< (vector-ref e 0) prev-end)
                                   (fail (string-append "Overlapping edits in " path)))
                                 (check (cdr xs) (vector-ref e 1)))))
                           (set! applied (+ applied (length sorted)))
                           (set! paths (cons path paths))
                           (set! slots (cons slot slots))
                           (set! plans (cons (cons slot (list->vector sorted)) plans))))))
                   raw-files)
                 (set! paths (reverse paths))
                 (set! slots (reverse slots))
                 (set! plans (reverse plans))
                 (view 'apply-peers "protocol-edit" plans)
                 (values
                   (ok-response req-id
                     (json-object
                       "applied" applied
                       "files" (list->vector
                                 (map (lambda (path slot)
                                        (let ((t (workspace 'buffer-text slot)))
                                          (json-object
                                            "path" path
                                            "id" (doc-id->string (workspace 'id slot))
                                            "revision" (content-id t)
                                            "size" (string-length t))))
                                      paths slots))))
                   #t 'client-open))))

            ((string=? method "buffer/undo")
             (view 'undo-workspace)
             (values (ok-response req-id (json-object "ok" #t)) #t 'client-open))

            ((string=? method "buffer/redo")
             (view 'redo-workspace)
             (values (ok-response req-id (json-object "ok" #t)) #t 'client-open))

            ((string=? method "buffer/symbols")
             (let* ((slot (resolve-target-slot workspace params))
                    (mode (mode-name (workspace 'mode slot)))
                    (text (workspace 'buffer-text slot))
                    (untitled? (workspace 'untitled? slot))
                    (backend (syntax-backend (analyze-source mode text))))
               (let-values (((defs refs issue) (language-index mode text #f)))
                 (values
                   (ok-response req-id
                     (json-object
                       "path" (if untitled? "" (workspace 'path slot))
                       "revision" (content-id text)
                       "backend" (or backend "none")
                       "symbols" (list->vector
                                   (map (lambda (d)
                                          (json-object
                                            "name" (cdr d)
                                            "kind" "definition"
                                            "line" (line-of text (car d))))
                                        defs))))
                   #t #f))))

            ((string=? method "session/state")
             (let* ((i (cur-focused))
                    (text (workspace 'buffer-text i))
                    (size (string-length text))
                    (rev (content-id text))
                    (pt (max 0 (min size (view 'point i))))
                    (since-rev (field params "since_revision"))
                    (since-pt (field params "since_point"))
                    (buf-count (workspace 'count)))
               (if (and (str? since-rev) (equal? since-rev rev)
                        (int? since-pt) (= since-pt pt))
                   (values
                     (ok-response req-id
                       (json-object "unchanged" #t "buffer_count" buf-count))
                     #t #f)
                   (let* ((info (view 'line-at pt))
                          (line0 (vector-ref info 0))
                          (line-count (vector-ref info 1))
                          (range (view 'line-range line0))
                          (col (max 0 (- pt (vector-ref range 0))))
                          (untitled? (workspace 'untitled? i))
                          (mode (mode-name (workspace 'mode i)))
                          (styles (if (and (eq? #t (field params "include_styles"))
                                           (<= size 131072)
                                           (code-mode? mode))
                                      (let* ((raw (syntax-styles (analyze-source mode text)))
                                             (n (vector-length raw)))
                                        (if (> n 4096)
                                            (let ((clipped (make-vector 4096)))
                                              (do ((k 0 (+ k 1))) ((= k 4096) clipped)
                                                (vector-set! clipped k (vector-ref raw k))))
                                            raw))
                                      '#())))
                     (values
                       (ok-response req-id
                         (json-object
                           "unchanged" #f
                           "id" (doc-id->string (workspace 'id i))
                           "name" (workspace 'name i)
                           "path" (if untitled? "" (workspace 'path i))
                           "mode" (symbol->string mode)
                           "dirty" (workspace 'dirty? i)
                           "read_only" (and (workspace 'auxiliary i) #t)
                           "revision" rev
                           "size" size
                           "point" pt
                           "line" (+ 1 line0)
                           "column" col
                           "line_count" line-count
                           "buffer_count" buf-count
                           "styles" styles
                           "text" text))
                       #t #f)))))

            ((string=? method "buffer/new")
             (let* ((name (field params "name"))
                    (slot (cond ((and (str? name) (positive? (string-length name)))
                                 (workspace 'generate name))
                                (else (workspace 'new)))))
               (navigate 'select slot)
               (values (ok-response req-id (buffer-info workspace cur-focused slot)) #t 'client-open)))

            ((string=? method "buffer/search")
             (let* ((query (field params "query"))
                    (re? (eq? #t (field params "regexp")))
                    (back? (eq? #t (field params "backward")))
                    (i (cur-focused))
                    (text (workspace 'buffer-text i))
                    (size (string-length text))
                    (from (let ((v (field params "from")))
                            (max 0 (min size (if (int? v) v (view 'point i)))))))
               (unless (and (str? query) (positive? (string-length query)))
                 (bad-params "query must be a nonempty string"))
               (let ((find-fwd
                       (lambda (start)
                         (if re?
                             (regexp-find query text start size #f)
                             (let ((at (find-string text query start)))
                               (and at (cons at (+ at (string-length query))))))))
                     (find-bwd
                       (lambda (limit)
                         (let ((qlen (string-length query)))
                           (let loop ((pos (min limit (- size qlen))))
                             (cond ((< pos 0) #f)
                                   ((string=? query (substring text pos (+ pos qlen)))
                                    (cons pos (+ pos qlen)))
                                   (else (loop (- pos 1)))))))))
                 (let-values (((hit wrapped?)
                               (if back?
                                   (let ((r (if re? #f (find-bwd (max 0 (- from 1))))))
                                     (if r (values r #f)
                                         (if re? (values #f #f) (values (find-bwd size) #t))))
                                   (let ((r (find-fwd from)))
                                     (if r (values r #f) (values (find-fwd 0) #t))))))
                   (if hit
                       (begin
                         (view 'seek (car hit) #f)
                         (values
                           (ok-response req-id
                             (json-object
                               "found" #t
                               "start" (car hit)
                               "end" (cdr hit)
                               "line" (line-of text (car hit))
                               "wrapped" wrapped?))
                           #t 'client-open))
                       (values (ok-response req-id (json-object "found" #f)) #t #f))))))

            ((string=? method "buffer/switch")
             (let* ((n (workspace 'count))
                    (cur (cur-focused))
                    (id (field params "id"))
                    (name (field params "name"))
                    (dir (or (field params "direction") "next"))
                    (target
                      (cond
                        ((str? id)
                         (find (lambda (i) (string=? id (doc-id->string (workspace 'id i)))) (iota n)))
                        ((str? name)
                         (find (lambda (i) (string=? name (workspace 'name i))) (iota n)))
                        ((equal? dir "prev") (modulo (- cur 1) n))
                        (else (modulo (+ cur 1) n)))))
               (unless target (fail "Buffer not found"))
               (navigate 'select target)
               (values (ok-response req-id (buffer-info workspace cur-focused target)) #t 'client-open)))

            ((string=? method "buffer/seek")
             (let* ((pt (field params "point"))
                    (size (view 'size)))
               (unless (int? pt) (bad-params "point must be an integer"))
               (let ((pos (max 0 (min size pt))))
                 (view 'seek pos #f)
                 (values (ok-response req-id (json-object "point" pos)) #t 'client-open))))

            ((string=? method "buffer/insert")
             (let* ((i (cur-focused))
                    (txt (field params "text"))
                    (expected-rev (field params "expected_revision")))
               (when (workspace 'auxiliary i) (fail "Buffer is read-only"))
               (unless (and (str? txt) (not (memv #\nul (string->list txt))))
                 (bad-params "text must be a string without NUL bytes"))
               (let* ((current (workspace 'buffer-text i))
                      (actual-rev (content-id current))
                      (size (string-length current))
                      (pt (max 0 (min size (view 'point i)))))
                 (when (and (str? expected-rev) (not (equal? expected-rev actual-rev)))
                   (fail (format "Revision mismatch: expected ~a, got ~a" expected-rev actual-rev)))
                 (view 'apply-peers "protocol-insert" (list (cons i (vector (vector pt pt txt)))))
                 (let* ((new-pt (+ pt (string-length txt)))
                        (after (workspace 'buffer-text i)))
                   (view 'seek (min (string-length after) new-pt) #f)
                   (values (ok-response req-id
                             (json-object "point" new-pt "revision" (content-id after)))
                           #t 'client-open)))))

            ((string=? method "buffer/delete")
             (let* ((i (cur-focused))
                    (count (field params "count"))
                    (expected-rev (field params "expected_revision")))
               (when (workspace 'auxiliary i) (fail "Buffer is read-only"))
               (unless (int? count) (bad-params "count must be an integer"))
               (let* ((current (workspace 'buffer-text i))
                      (actual-rev (content-id current))
                      (size (string-length current))
                      (pt (max 0 (min size (view 'point i))))
                      (a (max 0 (min size (if (negative? count) (+ pt count) pt))))
                      (b (max 0 (min size (if (negative? count) pt (+ pt count))))))
                 (when (and (str? expected-rev) (not (equal? expected-rev actual-rev)))
                   (fail (format "Revision mismatch: expected ~a, got ~a" expected-rev actual-rev)))
                 (when (< a b)
                   (view 'apply-peers "protocol-delete" (list (cons i (vector (vector a b "")))))
                   (view 'seek a #f))
                 (let ((after (workspace 'buffer-text i)))
                   (values (ok-response req-id
                             (json-object "point" a "revision" (content-id after)))
                           #t 'client-open)))))

            ((string=? method "buffer/save")
             (let ((has-target? (or (field params "id") (field params "path")))
                   (no-async (lambda args (error 'save "Async save formatters unsupported over RPC"))))
               (let ((msg (if has-target?
                              (let ((slot (resolve-target-slot workspace params)))
                                (workspace 'save slot no-async))
                              (workspace 'save-all no-async))))
                 (values (ok-response req-id (json-object "ok" #t "message" (if (str? msg) msg "Saved")))
                         #t #f))))

            ((string=? method "proposal/open")
             (let ((title (let ((t (field params "title")))
                            (cond ((not t) "Proposal")
                                  ((and (str? t) (positive? (string-length t))) t)
                                  (else (bad-params "title must be a nonempty string")))))
                   (raw-files (field params "files")))
               (unless (and (vector? raw-files) (<= 1 (vector-length raw-files) 128))
                 (bad-params "files must be an array of 1 to 128 file edit specs"))
               (let ((specs
                       (map (lambda (entry)
                              (unless (list? entry) (bad-params "Each file entry must be an object"))
                              (let ((path (validate-local-path (field entry "path")))
                                    (rev (field entry "expected_revision"))
                                    (edits (field entry "edits")))
                                (unless (or (not rev) (eq? rev 'null) (str? rev))
                                  (bad-params "expected_revision must be a string or null"))
                                (unless (and (vector? edits) (<= 1 (vector-length edits) 4096))
                                  (bad-params "edits must be a non-empty array"))
                                (list path
                                      (and (str? rev) rev)
                                      (map (lambda (e)
                                             (unless (list? e) (bad-params "Each edit must be an object"))
                                             (let ((a (field e "start"))
                                                   (b (field e "end"))
                                                   (txt (field e "text")))
                                               (unless (and (int? a) (int? b) (<= 0 a b) (str? txt)
                                                            (not (memv #\nul (string->list txt))))
                                                 (bad-params "Invalid edit range or text"))
                                               (vector a b txt)))
                                           (vector->list edits)))))
                            (vector->list raw-files))))
                 (values (ok-response req-id
                           (json-object "ok" #t "title" title "files" (length specs)))
                         #t (cons 'proposal-open (cons title specs))))))

            ((string=? method "buffer/kill")
             (let* ((force? (eq? #t (field params "force")))
                    (i (cur-focused)))
               (when (and (not force?) (workspace 'dirty? i))
                 (fail "Buffer has unsaved edits (pass force: true to discard)"))
               (navigate 'close)
               (values (ok-response req-id (buffer-info workspace cur-focused (cur-focused)))
                       #t 'client-open)))

            ((string=? method "command/list")
             (unless list-commands (fail "Command runner not available"))
             (let* ((query (let ((q (field params "query"))) (if (str? q) q "")))
                    (limit (let ((m (field params "limit")))
                             (if (and (int? m) (positive? m)) (min m 200) 50)))
                    (entries (list-commands))
                    (matches? (and (positive? (string-length query)) (orderless-matcher query)))
                    (out '())
                    (count 0))
               (for-each
                 (lambda (entry)
                   (when (< count limit)
                     (let* ((spec (car entry))
                            (name (vector-ref spec 0))
                            (doc (if (> (vector-length spec) 1) (vector-ref spec 1) ""))
                            (keys (if (> (vector-length spec) 2) (vector-ref spec 2) '#())))
                       (when (and (not (member name blocked-rpc-commands))
                                  (or (not matches?) (matches? (string-foldcase name))))
                         (set! out (cons (json-object "name" name "doc" doc "keys" keys) out))
                         (set! count (+ count 1))))))
                 entries)
               (values (ok-response req-id (json-object "commands" (list->vector (reverse out))))
                       #t #f)))

            ((string=? method "command/run")
             (unless (and list-commands run-command) (fail "Command runner not available"))
             (let* ((name (field params "name"))
                    (prefix (let ((p (field params "prefix"))) (if (int? p) p 1))))
               (unless (and (str? name) (positive? (string-length name)))
                 (bad-params "name must be a nonempty string"))
               (when (member name blocked-rpc-commands)
                 (fail "Evaluation commands are disabled over RPC"))
               (let ((entry (find (lambda (h) (equal? name (vector-ref (car h) 0)))
                                  (list-commands))))
                 (unless entry (fail (string-append "Unknown command: " name)))
                 (let ((res (run-command entry prefix)))
                   (values
                     (ok-response req-id
                       (json-object "ok" #t "command" name
                                    "message" (if (str? res) res "")))
                     #t 'client-open)))))

            ((string=? method "session/subscribe")
             (let ((enabled? (let ((entry (assoc "enabled" params)))
                               (or (not entry) (not (eq? #f (cdr entry)))))))
               (values (ok-response req-id (json-object "subscribed" enabled?))
                       #t (cons 'subscribe enabled?))))

            ((string=? method "server/shutdown")
             (unless daemon (fail "Only a daemon accepts server/shutdown"))
             (when (exists (lambda (j) (workspace 'dirty? j)) (iota (workspace 'count)))
               (fail "Unsaved edits. Save or discard them in the editor"))
             (values (ok-response req-id (json-object "ok" #t)) #f 'server-shutdown))

            (else
             (values (error-response req-id -32601 (string-append "Method not found: " method))
                     #t #f)))))))

  (define (protocol-state-notification workspace view)
    (let* ((i (view 'slot))
           (text (workspace 'buffer-text i))
           (rev (content-id text))
           (pt (max 0 (min (string-length text) (view 'point i))))
           (dirty? (workspace 'dirty? i))
           (cnt (workspace 'count))
           (id (workspace 'id i))
           (sig (list id rev pt dirty? cnt))
           (msg (json-write
                  (json-object
                    "jsonrpc" "2.0"
                    "method" "session/changed"
                    "params" (json-object
                               "id" (doc-id->string id)
                               "name" (workspace 'name i)
                               "revision" rev
                               "point" pt
                               "dirty" dirty?
                               "buffer_count" cnt)))))
      (values sig msg)))
)
