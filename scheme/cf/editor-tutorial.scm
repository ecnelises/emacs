;; SPDX-License-Identifier: GPL-3.0-or-later
;; Exercises run in an ordinary editable, temporary buffer. Check the
;; result, so remapped keys and different input devices work equally well.
(library (cf editor-tutorial)
  (export editor-tutorial-commands)
  (import (chezscheme) (cf interactive) (only (cf i18n) ui-language)
          (only (cf arguments) current-prefix-argument))

  (define-record-type course (fields origin language (mutable index)))
  (define-record-type exercise (fields title instructions sample answer hint))
  (define keys
    '(("C-c C-c" . tutorial-check)
      ("C-c C-r" . tutorial-retry)
      ("C-c C-p" . tutorial-previous)
      ("C-c C-n" . tutorial-next)
      ("C-c C-k" . tutorial-quit)))

  (define (tr course en zh) (if (eq? (course-language course) 'zh-CN) zh en))
  (define (lessons course)
    (define (t en zh) (tr course en zh))
    (vector
      (make-exercise
        (t "Move the cursor" "移动光标")
        (t "Plan a trip in this temporary buffer. Nothing here needs saving.\nC-n means hold Ctrl and press n. C-g cancels a command.\n\nTry C-f and C-b for one character, C-n and C-p for one line.\nC-a goes to the start of a line, C-e to its end.\nMove to the end of the second stop. Hold Ctrl and press c twice."
           "在临时缓冲区里安排一次旅行。练习不用保存。\nC-n 表示按住 Ctrl 再按 n。按 C-g 取消当前命令。\n\n用 C-f 和 C-b 前后移动一个字符，用 C-n 和 C-p 上下移动一行。\nC-a 到行首，C-e 到行尾。\n请移到第二站的行尾，再按住 Ctrl 连按两次 c。")
        "Home\nStation\nHarbor" (string-length "Home\nStation")
        (t "Try C-c C-r, then C-n C-e. Stop just after Station."
           "按 C-c C-r 重试，再按 C-n C-e。停在 Station 后面。"))
      (make-exercise
        (t "Change a departure time" "改发车时间")
        (t "The train leaves five minutes later. Change 08:10 to 08:15.\nPress C-e, then Backspace once and type 5.\nCheck the result with C-c C-c."
           "列车推迟五分钟发车。把 08:10 改成 08:15。\n按 C-e，再按一次退格键，输入 5。\n按 C-c C-c 检查结果。")
        "Train 08:10" "Train 08:15"
        (t "Keep the rest of the line. Change only the last digit."
           "保留这一行的其他内容，只改最后一位数字。"))
      (make-exercise
        (t "Recover a line" "撤销误删")
        (t "Try C-k to cut from the cursor to the end of the line.\nNow press C-x u (Ctrl+x, release Ctrl, then u) to undo.\nKeep the restored word and add ! at its end with C-e then !"
           "按 C-k，剪切从光标位置到行尾的文字。\n按 C-x u 撤销，先按 Ctrl+x，松开 Ctrl 后再按 u。\n在恢复的单词后加一个英文感叹号。按 C-e，再输入 !")
        "Passport" "Passport!"
        (t "Restore Passport, then add one exclamation mark."
           "先恢复 Passport，再在末尾加一个英文感叹号。"))
      (make-exercise
        (t "Move the ticket" "移动车票")
        (t "C-k keeps the cut text in the kill ring. C-y inserts it again.\nMove Ticket down to the blank line without moving Map.\nTry C-k, C-n, C-a, C-y. Leave the first line empty."
           "C-k 把剪下的文字放入剪切环。C-y 把它插入光标处。\n把 Ticket 移到下一行空白处，让 Map 留在原位。\n试试 C-k、C-n、C-a、C-y。第一行要留空。")
        "Ticket\n\nMap" "\nTicket\nMap"
        (t "The three lines should be blank, Ticket, Map."
           "三行依次是空行、Ticket、Map。"))
      (make-exercise
        (t "Copy a word" "复制单词")
        (t "M-f means Meta+f. Try Alt or Option, or press Esc and then f.\nSet the mark with Ctrl+Space and move one word with M-f.\nCopy with M-w. Go to the end with C-e and paste with C-y.\nIf Ctrl+Space switches inputs, select tea with the mouse."
           "M-f 表示 Meta+f，可用 Alt 或 Option，也可以先按 Esc 再按 f。\n按 Ctrl+空格设置标记，按 M-f 向前移动一个单词。\n按 M-w 复制，再按 C-e 到行尾，按 C-y 粘贴。\n如果 Ctrl+空格会切换输入法，也可以用鼠标选中 tea。")
        "tea + " "tea + tea"
        (t "Copy just the first three letters. Aim for tea + tea."
           "只复制开头的三个字母，结果应为 tea + tea。"))
      (make-exercise
        (t "Find the ferry" "搜索渡口")
        (t "In a terminal or on Mac, press C-s and type Pier.\nPress C-s again for the next match, then Return.\nOn Windows and GTK, use Ctrl+Shift+F, type Pier and press Return.\nRepeat to reach the second Pier. C-g cancels a search."
           "在终端或 Mac 上按 C-s，输入 Pier，再按 C-s 找下一个，按回车结束。\n在 Windows 和 GTK 窗口里按 Ctrl+Shift+F，输入 Pier 并回车。\n重复一次找到第二个 Pier。按 C-g 取消搜索。")
        "Pier 1   closed\nPier 2   boarding" (string-length "Pier 1   closed\nPier")
        (t "Stop immediately after the second Pier, before the space."
           "停在第二个 Pier 后面、空格之前。"))
      (make-exercise
        (t "Run a command by name" "按名称执行命令")
        (t "Press M-x, type upcase-word and press Return.\nThe next word should turn into capital letters.\nTry C-h k followed by M-u to inspect its shortcut. Press q to return."
           "按 M-x，输入 upcase-word 并回车，把下一个单词转成大写。\n还可以按 C-h k，再按 M-u 查看对应的快捷键说明。\n按 q 从帮助页返回。")
        "welcome aboard" "WELCOME aboard"
        (t "Start at the first letter and run M-x upcase-word."
           "从第一个字母前开始，运行 M-x upcase-word。"))
      (make-exercise
        (t "Two views of one buffer" "同一缓冲区的两个窗口")
        (t "C-x 2 splits the window. C-x o switches to the next window.\nIn the second view, press C-e and type !. Both views change.\nUse C-x 0 to close the extra view. If space is tight, just add !"
           "按 C-x 2 上下分窗，C-x o 切到下一个窗口。\n在另一个视图按 C-e，输入 !，两个窗口里的文字会一起变化。\n用 C-x 0 关掉多出的窗口。如果空间不够，直接在行末加 ! 即可。")
        "Land" "Land!"
        (t "Add ! at the end of Land in either view." "在任一窗口里给 Land 加上英文感叹号。"))
      (make-exercise
        (t "Your next trip" "接下来自己试试")
        (t "C-x C-f opens a file. C-x C-s saves it. C-x b switches buffers.\nC-c W opens Workbench. Press l there to learn Scheme.\nC-h i opens the manuals. C-h t starts this tutorial again.\n\nPress C-c C-p to revisit a lesson or C-c C-c to finish."
           "C-x C-f 打开文件，C-x C-s 保存，C-x b 切换缓冲区。\nC-c W 打开工作台，再按 l 学习 Scheme。\nC-h i 打开手册。以后可以用 C-h t 重新开始教程。\n\n按 C-c C-p 回顾上一课，或按 C-c C-c 结束。")
        "" #t "")))

  (define (screen course index)
    (let* ((steps (lessons course)) (lesson (vector-ref steps index))
           (intro (format "~a   ~a/~a   ~a\n\n~a\n\n~a\n~a\n\n"
                    (tr course "Rev Emacs Tutorial" "Rev Emacs 入门")
                    (+ index 1) (vector-length steps) (exercise-title lesson)
                    (exercise-instructions lesson)
                    (tr course "C-c C-c check    C-c C-r retry    C-c C-k quit"
                               "C-c C-c 检查    C-c C-r 重试    C-c C-k 退出")
                    (tr course "C-c C-p previous    C-c C-n skip"
                               "C-c C-p 上一课    C-c C-n 跳过"))))
      (values lesson intro (string-append intro (exercise-sample lesson)))))

  (define (start ctx alternate?)
    (define language
      (if alternate?
          (if (eq? (ui-language) 'zh-CN) 'en 'zh-CN)
          (ui-language)))
    (define existing
      (find (lambda (i)
              (let ((state (ctx 'auxiliary i)))
                (and (course? state) (eq? language (course-language state)))))
            (iota (ctx 'count))))
    (if existing
        (let ((c (ctx 'auxiliary existing)))
          (ctx 'jump existing #f)
          (tr c "Tutorial resumed" "继续教程"))
        (let ((c (make-course (ctx 'buffer-id (ctx 'slot)) language 0)))
          (let-values (((lesson intro text) (screen c 0)))
            (ctx 'make-auxiliary (tr c "*Tutorial*" "*入门教程*") text c keys #f (string-length intro))
            (string-append
              (tr c "Try C-n C-e, then C-c C-c" "试试 C-n C-e，再按 C-c C-c")
              (if (eq? language (ui-language))
                  (tr c "   C-h T 中文教程" "   C-h T English tutorial")
                  ""))))))

  (define (act ctx action)
    (define c (ctx 'auxiliary))
    (define (leave)
      (ctx 'finish-auxiliary '() (course-origin c) #f)
      (tr c "Tutorial closed" "已退出教程"))
    (define (go index)
      (if (or (< index 0) (>= index (vector-length (lessons c))))
          (tr c "No more lessons in this direction" "已经到头了")
          (let-values (((lesson intro text) (screen c index)))
            ;; Only the disposable practice buffer loses its undo history.
            (ctx 'refresh-output c text (string-length intro) #t)
            (course-index-set! c index)
            (if (eq? action 'check)
                (string-append (tr c "Correct!   " "答对了！   ") (exercise-title lesson))
                (exercise-title lesson)))))
    (unless (course? c) (error 'tutorial "Open the tutorial with C-h t"))
    (let ((i (course-index c)))
      (case action
        ((quit) (leave))
        ((retry) (go i))
        ((previous) (go (- i 1)))
        ((next) (go (+ i 1)))
        (else
         (let-values (((lesson intro initial) (screen c i))
                      ((p m) (ctx 'selection)))
           (let ((answer (exercise-answer lesson)) (text (ctx 'view 'visible)))
             (cond
               ((eq? answer #t) (leave))
               ((and (integer? answer) (equal? initial text) (= p (+ (string-length intro) answer)))
                (go (+ i 1)))
               ((and (string? answer) (equal? text (string-append intro answer)))
                (go (+ i 1)))
               (else (string-append (exercise-hint lesson) "   C-c C-r")))))))))

  (define (editor-tutorial-commands)
    (define (command name doc action)
      (session-command name doc '#() (lambda (ctx) (act ctx action))))
    (list (session-command "help-with-tutorial" "Practice editing. With a prefix, open the other language."
                           '#("C-h t" "F1 t") (lambda (ctx) (start ctx (current-prefix-argument))))
          (session-command "help-with-tutorial-other-language" "Practice editing in the other language."
                           '#("C-h T" "F1 T") (lambda (ctx) (start ctx #t)))
          (command "tutorial-check" "Check the exercise and continue." 'check)
          (command "tutorial-retry" "Reset this exercise." 'retry)
          (command "tutorial-next" "Skip to the next exercise." 'next)
          (command "tutorial-previous" "Repeat the previous exercise." 'previous)
          (command "tutorial-quit" "Discard the practice buffer and return." 'quit))))
