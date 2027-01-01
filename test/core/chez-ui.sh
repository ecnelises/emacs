#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Dedicated production renderer test. No personal profile or notes.
set -eu
dir=$(mktemp -d)
# Keep the Dired fixture out of the sidebar workspace.
entries=$(mktemp -d)
export CHEZ_EDITOR_STATE=off CHEZ_EDITOR_TEST_BACKGROUND=1 CHEZ_TEST_GPU_READBACK=1
export CF_UI_PROBE="$2"
unset EMACS_COCOA_METAL CHEZ_EDITOR_PROFILE CF_UI_LSP CF_UI_ORG_EDIT CF_UI_EDIT CF_UI_SOURCE CF_UI_SEQUENCE CF_UI_COLORS
unset CONFIG_THEME CF_UI_EVIL CF_UI_PREEDIT CF_UI_MIXED CF_UI_ORG_COLORS CF_UI_LONG CF_UI_CAPTURE CF_UI_OUTLINE CF_UI_LESSON CF_UI_STARTED
if command -v latex >/dev/null && command -v dvipng >/dev/null; then
  export CHEZ_TEST_LATEX=1
fi
long="$dir/Weekly-项目讨论材料-2026-very-long-filename-for-the-directory-layout-check.org"
trap 'rm -f "$dir/capture.org" "$dir/lists.org" "$dir/hints.c" "$dir/input.c" "$dir/window.cpp" "$dir/typing.txt" "$dir/git-rebase-todo" "$dir/daily.org" "$dir/.ui.scm" "$dir/folder/preview.png" "$dir/folder"/row-*.txt "$entries/a.txt" "$entries/b.txt" "$long"; rmdir "$dir/folder" "$entries" "$dir"' EXIT
mkdir "$dir/folder"
touch "$entries/a.txt" "$entries/b.txt"
cp "$(dirname "$0")/../../doc/lispintro/cons-3.png" "$dir/folder/preview.png"
for i in $(seq 1 40); do touch "$dir/folder/row-$i.txt"; done
touch "$long"
cat >"$dir/daily.org" <<'ORG'
#+TITLE: 一周计划 / Weekly notes
#+AUTHOR: Editor [[file:folder/preview.png]]
* TODO Review 本周项目 :work:计划:
正文内容 First body line.
SCHEDULED: <2026-12-21 Mon>
:PROPERTIES:
:CUSTOM_ID: weekly
:END:
** 第二级 / Notes :tag:
*** 第三级 / Links
    *bold* /italic/ _underlined_ +strike+ =literal= ~code~
    [[file:daily.org][返回文档]]  ▸ ▾ … ⌘ ⌥ ⇧ → ✓ 😀 👩🏽‍💻
**** Next
***** Details
****** Implementation
******* Review
******** Finish
- [ ] 整理材料
- [X] Write tests
#+begin_src scheme
(define (square x) (* x x))
#+end_src
#+STARTUP: show2levels num
#+STARTUP: descriptivelinks entitiespretty customtime shrink linkpreviews latexpreview
\alpha + \beta \rightarrow \gamma
$E=mc^2$
| <4>     | Data |
| Example | Test |
ORG
awk 'BEGIN { for (i=0; i<2200; i++) print "Line " i " in a long document." }' >>"$dir/daily.org"
printf '** Remote end :far:\nFar body\n\n\n* Peer heading\nAnother body\n' >>"$dir/daily.org"
cat "$3/init.scm" >"$dir/.ui.scm"
cat >>"$dir/.ui.scm" <<'SCM'
(import (cf extensions))
(when (getenv "CF_UI_EVIL")
  (set-default! 'evil-mode #t)
  (evil-define-key! 'normal "B" 'auto-theme)
  (evil-define-key! 'normal "Q" 'solarized-dark)
  (evil-define-key! 'normal "K" 'reset-theme))
(when (getenv "CF_UI_EDIT")
  (automatic-completion! #f)
  (define-completion-source! 'c 'dates
    (lambda (v)
      (let ((p (selection-point (view-selection v))))
        (and (>= p 3) (< p (view-size v)) (string=? (view-read v (- p 3) (+ p 1)) "@du尾")
             (list (completion-candidate (- p 3) (+ p 1) "@日期😀" "Date" "local")))))))
(set-default! 'org-agenda-files '())
(when (or (getenv "CF_UI_ORG_EDIT") (getenv "CF_UI_CAPTURE"))
  (when (member (getenv "CF_UI_CAPTURE") '("body" "current"))
    (editor-display! 'solarized-light #t #t "IBM Plex Mono" 23 "PingFang SC"))
  (editor-theme! 'solarized-light #f)
  (when (equal? (getenv "CF_UI_CAPTURE") "current")
    (set-default! 'org-capture-split-window #f))
  (when (equal? (getenv "CF_UI_CAPTURE") "empty")
    (set-default! 'org-capture-templates '(("p" "Plain" plain default "%?"))))
  (when (equal? (getenv "CF_UI_CAPTURE") "body")
    (set-default! 'org-capture-templates '(("p" "Plain" plain default "Text\n%?"))))
  (set-default! 'org-default-notes-file (string-append (getenv "HOME") "/capture.org"))
  (set-default! 'org-table-header-line-p #t)
  (set-default! 'org-use-speed-commands #t))
(load-shared-object (getenv "CF_UI_PROBE"))
(when (getenv "CF_UI_LONG")
  (let ((observe (foreign-procedure "cf_ui_long_edit" () int)))
    (command-hook! 'after-command
      (lambda (name path point)
        (when (and (equal? name "gui-edit") (= (observe) 4))
          (error 'test "Reject the fourth typed character"))))))
(unless (getenv "CF_UI_STARTED")
  (putenv "CF_UI_STARTED" "1")
  ((foreign-procedure "cf_ui_test" () void)))
SCM
if [ -n "${CHEZ_UI_ONLY_DIRED:-}" ] || [ -z "${CHEZ_UI_ONLY_PREEDIT:-}${CHEZ_UI_ONLY_MIXED:-}${CHEZ_UI_ONLY_LANGUAGE:-}${CHEZ_UI_ONLY_ORG_EDIT:-}${CHEZ_UI_ONLY_CAPTURE:-}${CHEZ_UI_ONLY_EDIT:-}" ]; then
  for backend in metal appkit; do
    HOME="$dir" XDG_CONFIG_HOME="$dir" EMACS_COCOA_METAL="$backend" CF_UI_DIRED=1 \
      "$1" --gui --scheme-init="$dir/.ui.scm" "$entries"
  done
  if [ -n "${CHEZ_UI_ONLY_DIRED:-}" ]; then exit 0; fi
fi
if [ -n "${CHEZ_UI_ONLY_PREEDIT:-}" ] || [ -z "${CHEZ_UI_ONLY_MIXED:-}${CHEZ_UI_ONLY_LANGUAGE:-}${CHEZ_UI_ONLY_ORG_EDIT:-}${CHEZ_UI_ONLY_CAPTURE:-}${CHEZ_UI_ONLY_EDIT:-}" ]; then
  printf '** Notes\n正文😀\n** Tail\n' >"$dir/lists.org"
  for backend in metal appkit; do
    if [ "$backend" = appkit ]; then export EMACS_COCOA_METAL=appkit; fi
    HOME="$dir" XDG_CONFIG_HOME="$dir" CF_UI_PREEDIT=1 "$1" --gui --scheme-init="$dir/.ui.scm" "$dir/lists.org"
    printf 'a😀c' >"$dir/typing.txt"
    HOME="$dir" XDG_CONFIG_HOME="$dir" CF_UI_EVIL=1 "$1" --gui --scheme-init="$dir/.ui.scm" "$dir/typing.txt"
    unset EMACS_COCOA_METAL
  done
  if [ -n "${CHEZ_UI_ONLY_PREEDIT:-}" ]; then exit 0; fi
fi
if [ -n "${CHEZ_UI_ONLY_MIXED:-}" ] || [ -z "${CHEZ_UI_ONLY_LANGUAGE:-}${CHEZ_UI_ONLY_ORG_EDIT:-}${CHEZ_UI_ONLY_CAPTURE:-}${CHEZ_UI_ONLY_EDIT:-}" ]; then
  for backend in metal appkit; do
    if [ "$backend" = appkit ]; then export EMACS_COCOA_METAL=appkit; fi
    printf '** Notes\n正文😀\n' >"$dir/lists.org"
    HOME="$dir" XDG_CONFIG_HOME="$dir" SHELL=/bin/sh ENV= CF_UI_MIXED=1 "$1" --gui --scheme-init="$dir/.ui.scm" "$dir/lists.org"
    printf '** Notes\n中x正文😀\n' | cmp - "$dir/lists.org"
    unset EMACS_COCOA_METAL
  done
  if [ -n "${CHEZ_UI_ONLY_MIXED:-}" ]; then exit 0; fi
fi
if [ -z "${CHEZ_UI_ONLY_LANGUAGE:-}${CHEZ_UI_ONLY_ORG_EDIT:-}${CHEZ_UI_ONLY_CAPTURE:-}" ]; then
  printf '😀 squareLocal sq' > "$dir/input.c"
  HOME="$dir" XDG_CONFIG_HOME="$dir" CF_UI_EDIT=1 "$1" --gui --scheme-init="$dir/.ui.scm" "$dir/input.c"
  printf '😀 squareLocal sqaaabz' | cmp - "$dir/input.c"
  printf 'pick abcd123 中文😀\npick bcde123 Second\n' >"$dir/git-rebase-todo"
  HOME="$dir" XDG_CONFIG_HOME="$dir" CF_UI_SEQUENCE=1 "$1" --gui --scheme-init="$dir/.ui.scm" "$dir/git-rebase-todo"
  printf 'pick abcd123 中文😀\nfixup bcde123 Second\n' | cmp - "$dir/git-rebase-todo"
  awk 'BEGIN {print "int first = 42; /* 中文😀"; for(i=0;i<32000;i++) print "ignored content"; print "FinalComment\n*/\nint last = 7491;"}' > "$dir/window.cpp"
  HOME="$dir" XDG_CONFIG_HOME="$dir" CF_UI_SOURCE=1 "$1" --gui --scheme-init="$dir/.ui.scm" "$dir/window.cpp"
  awk 'BEGIN { print "int sample = 314;"; for (i=0; i<1536; i++) print "int item = 27;"; print "// finish */\nint tail = 971;" }' > "$dir/window.cpp"
  HOME="$dir" XDG_CONFIG_HOME="$dir" CF_UI_COLORS=1 "$1" --gui --scheme-init="$dir/.ui.scm" "$dir/window.cpp"
  HOME="$dir" XDG_CONFIG_HOME="$dir" EMACS_COCOA_METAL=appkit CF_UI_COLORS=1 "$1" --gui --scheme-init="$dir/.ui.scm" "$dir/window.cpp"
  awk 'BEGIN { print "* TODO Intro 中文😀\nBody"; for (i=0; i<10000; i++) print "* TODO 计划 😀\n正文"; print "* TODO LastHeading\nTail" }' > "$dir/lists.org"
  HOME="$dir" XDG_CONFIG_HOME="$dir" CF_UI_ORG_COLORS=1 "$1" --gui --scheme-init="$dir/.ui.scm" "$dir/lists.org"
  HOME="$dir" XDG_CONFIG_HOME="$dir" EMACS_COCOA_METAL=appkit CF_UI_ORG_COLORS=1 "$1" --gui --scheme-init="$dir/.ui.scm" "$dir/lists.org"
  awk 'BEGIN { for (i=0; i<1048576; i++) printf "x"; print "\nEnd" }' > "$dir/typing.txt"
  HOME="$dir" XDG_CONFIG_HOME="$dir" CF_UI_LONG=1 "$1" --gui --scheme-init="$dir/.ui.scm" "$dir/typing.txt"
  HOME="$dir" XDG_CONFIG_HOME="$dir" EMACS_COCOA_METAL=appkit CF_UI_LONG=1 "$1" --gui --scheme-init="$dir/.ui.scm" "$dir/typing.txt"
  if [ -n "${CHEZ_UI_ONLY_EDIT:-}" ]; then exit 0; fi
fi
if [ -z "${CHEZ_UI_ONLY_LANGUAGE:-}" ]; then
  make_capture_target () {
    awk 'BEGIN {print "#+STARTUP: show2levels"; for(i=0;i<1500;i++) print "* Heading " i "\nBody text in this section."}' >"$dir/capture.org"
  }
  if [ -z "${CHEZ_UI_ONLY_CAPTURE:-}" ]; then
    printf '* Work [1/2]\n- [X] First\n- [ ] 第二项\n  + Child\n' > "$dir/lists.org"
    make_capture_target
    HOME="$dir" XDG_CONFIG_HOME="$dir" CF_UI_ORG_EDIT=1 "$1" --gui --scheme-init="$dir/.ui.scm" "$dir/lists.org"
    HOME="$dir" XDG_CONFIG_HOME="$dir" CF_UI_LESSON=1 "$1" --gui --scheme-init="$dir/.ui.scm" "$dir/lists.org"
  fi
  for backend in metal appkit; do
    if [ "$backend" = appkit ]; then export EMACS_COCOA_METAL=appkit; fi
    if [ -z "${CHEZ_UI_ONLY_CAPTURE:-}" ]; then
      awk 'BEGIN { print "* Parent\nBody\n** Child\nText"; for(i=0;i<10000;i++) print "*** Task " i }' >"$dir/lists.org"
      HOME="$dir" XDG_CONFIG_HOME="$dir" CF_UI_OUTLINE=1 "$1" --gui --scheme-init="$dir/.ui.scm" "$dir/lists.org"
    fi
    for layout in split current empty body; do
      make_capture_target
      HOME="$dir" XDG_CONFIG_HOME="$dir" CF_UI_CAPTURE="$layout" "$1" --gui --scheme-init="$dir/.ui.scm" "$dir/capture.org"
      case "$layout" in
        empty) expected='中文😀' ;;
        body) expected='中文😀'
              test "$(tail -n 2 "$dir/capture.org" | head -n 1)" = Text ;;
        *) expected='* TODO 中文😀' ;;
      esac
      tail -n 1 "$dir/capture.org" | grep -Fx "$expected"
    done
    unset EMACS_COCOA_METAL
  done
  rm -f "$dir/capture.org"
  if [ -n "${CHEZ_UI_ONLY_ORG_EDIT:-}${CHEZ_UI_ONLY_CAPTURE:-}" ]; then exit 0; fi
  "$1" --gui --scheme-init="$dir/.ui.scm" "$dir/daily.org"
  echo "Default GPU text, Org first draw and folding, M-x, named buffers, file minibuffer and Dired passed"
fi
if command -v python3 >/dev/null; then
  export CF_UI_LSP=1 CF_UI_PYTHON="$(command -v python3)"
  export CF_UI_ACTIONS="$(cd "$(dirname "$0")" && pwd)/code-actions-workflow.py"
  printf '😀x\r\nfoo()\r\n' > "$dir/hints.c"
  echo "(editor-server! 'c (getenv \"CF_UI_PYTHON\") (getenv \"CF_UI_ACTIONS\") \"--stub\")" >> "$dir/.ui.scm"
  "$1" --gui --scheme-init="$dir/.ui.scm" "$dir/hints.c"
  printf '😀x\r\nfoo()\r\n' | cmp - "$dir/hints.c"
fi
