;; SPDX-License-Identifier: GPL-3.0-or-later
(library (cf tutorial)
  (export scheme-lesson)
  (import (chezscheme))
  (define scheme-lesson
";; Learn Scheme    定制你的 Rev Emacs
;; C-c z p = Ctrl+C, z, p    确认预览时输入 yes 回车
;; 1  Change the theme. 把 light 改成 dark，预览一次。
(import (cf extensions) (cf palette))
(editor-theme! 'solarized-light)

;; 2  Try a key. 预览后选中下一行的三个汉字，按 Ctrl+C 再按 j。
;; 山海经
(define-interactive (my-wrap ctx) \"Wrap selected text\"
  (insert! \"《\" (region-string) \"》\"))
(global-set-key! \"C-c j\" 'my-wrap)

;; 3  Make it yours. 把上面的书名号换成 [ 和 ]，再预览。
;; 选中 hello 试试。把 (region-string) 换成
;; (string-upcase (region-string))，让 hello 变成 [HELLO]。
;; 想换快捷键？改掉 C-c j 里的 j，再按 C-h k 查看新键。

;; C-x u  Undo 撤销编辑       C-c z u  Restore 恢复上次预览的代码
;; C-c , R  Reload 恢复磁盘配置。预览影响当前会话，不自动保存。
;; C-c W i  Edit init.scm 把喜欢的代码复制到配置里再保存。
"))
