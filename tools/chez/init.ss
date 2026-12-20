;; SPDX-License-Identifier: GPL-3.0-or-later
;; Standalone user profile. Keep C-c e available for Workbench's terminal.
(import (chezscheme))
(library-directories (cons (path-parent (car (command-line))) (library-directories)))
(import (cf peer) (cf daily) (cf editor) (cf hooks) (cf org) (cf consult) (cf workbench))

;; Restore point only when the saved file contents still match.
(remember-positions! #t)
(recent-files! 300)
(kill-ring-limit! 60)
(anzu-mode! #t)
(editor-display! 'light 'code #t "IBM Plex Mono" 17 "PingFang SC")

;; Later suffix rules override earlier ones. Zero keeps literal tabs.
(editor-mode! 'scheme '(".ss" ".scm" ".sls" ".sps") ";;" 2)
(editor-mode! 'elisp '(".el") ";;" 2)
(editor-mode! 'c '(".c" ".h" ".m") "//" 2)
(editor-mode! 'cpp '(".cc" ".cpp" ".hpp" ".mm" ".cxx") "//" 2)
(editor-mode! 'go '(".go") "//" 4)
(editor-mode! 'rust '(".rs") "//" 4)
(editor-mode! 'swift '(".swift") "//" 4)
(editor-mode! 'javascript '(".js" ".mjs" ".jsx") "//" 2)
(editor-mode! 'typescript '(".ts" ".tsx") "//" 2)
(editor-mode! 'json '(".json") #f 2)
(editor-mode! 'yaml '(".yaml" ".yml") "#" 2)
(editor-mode! 'typst '(".typ") "//" 2)
(editor-mode! 'python '(".py") "#" 4)
(editor-mode! 'shell '(".sh" ".zsh" ".bash") "#" 2)
(editor-mode! 'ruby '(".rb") "#" 2)

(editor-mode! 'css '(".css") #f 2)
(editor-mode! 'html '(".html" ".htm") #f 2)
(editor-mode! 'markdown '(".md" ".markdown") #f 2)

;; Nothing runs on visit. C-c l f formats stdin. C-c l s starts a server.
(editor-formatter! 'python "ruff" "format" "--stdin-filename" "%f" "-")
(editor-formatter! 'go "gofmt")
(editor-formatter! 'shell "shfmt" "-filename" "%f")
(editor-formatter! 'rust "rustfmt" "--emit" "stdout")
(editor-formatter! 'swift "swift-format" "format")
(for-each (lambda (mode)
            (editor-formatter! mode "clang-format" "--assume-filename=%f")
            (editor-server! mode "clangd" "--background-index=false" "--clang-tidy=false"
                            "--enable-config=false" "--log=error"))
          '(c cpp))
(for-each (lambda (mode) (editor-formatter! mode "prettier" "--stdin-filepath" "%f"))
          '(javascript typescript json yaml css html markdown))
(editor-server! 'go "gopls")
(editor-server! 'python "pylsp")
(editor-server! 'rust "rust-analyzer")

(define prefix "C-c ,")
(define settings
  '#(#("use-dialog-box" 0) #("use-short-answers" 1)
     #("mouse-yank-at-point" 1) #("save-interprogram-paste-before-kill" 1)
     #("set-mark-command-repeat-pop" 1) #("inhibit-startup-screen" 1)
     #("indent-tabs-mode" 0) #("scroll-conservatively" 8)))

(define bindings
  (vector-append
   (daily-bindings prefix)
   '#(#("s-s" "save") #("s-o" "open") #("s-z" "undo") #("s-Z" "redo")
      #("s-x" "cut") #("s-c" "copy") #("s-v" "paste") #("s-a" "select-all")
      #("C-x C-b" "buffers") #("C-x C-j" "directory"))))

(define (insert-text views args)
  (let* ((view (vector-ref views 0)) (point (peer-cursor view))
         (mark (or (vector-ref args 0) point)) (text (vector-ref args 1))
         (start (min point mark)))
    (editor-request view 'submit (vector (vector start (max point mark) text)))
    (vector (+ start (string-length text)) '#() 0)))

(profile-serve settings bindings
  (cons (command "insert-text" "Insert text or replace the selection."
                 '#("C-c , i") '#(#("string" "Insert: ")) insert-text)
        (append (daily-commands prefix)
                (if (standalone-profile?)
                    (append (org-commands) (consult-commands) (workbench-commands))
                    '()))))
