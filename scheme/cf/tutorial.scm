;; SPDX-License-Identifier: GPL-3.0-or-later
(library (cf tutorial)
  (export scheme-lesson)
  (import (chezscheme))
  (define (scheme-lesson language)
    (if (eq? language 'zh-CN)
";; 学习 Scheme    定制你的 Rev Emacs
;; C-c z p = Ctrl+C, z, p    确认预览时输入 yes 回车
;; 1  把 light 改成 dark，预览一次。
(import (cf extensions) (cf palette))
(editor-theme! 'solarized-light)

;; 2  预览后选中下一行的三个汉字，按 Ctrl+C 再按 j。
;; 山海经
(define-interactive (my-wrap ctx) \"为选中文字加上书名号\"
  (insert! \"《\" (region-string) \"》\"))
(global-set-key! \"C-c j\" 'my-wrap)

;; 3  把上面的书名号换成 [ 和 ]，再预览。
;; 选中 hello 试试。把 (region-string) 换成
;; (string-upcase (region-string))，让 hello 变成 [HELLO]。
;; 想换快捷键？改掉 C-c j 里的 j，再按 C-h k 查看新键。

;; C-x u  撤销编辑       C-c z u  恢复上次预览的代码
;; C-c , R  重新加载已保存的配置。预览只影响当前会话。
;; C-c W i  打开 init.scm，把喜欢的代码复制到配置里再保存。
"
";; Learn Scheme    Customize Rev Emacs
;; Preview with C-c z p (Ctrl+C, z, p). Type yes and press Return.
;; 1  Change light to dark and preview again.
(import (cf extensions) (cf palette))
(editor-theme! 'solarized-light)

;; 2  Select the word below and press Ctrl+C, then j.
;; hello
(define-interactive (my-wrap ctx) \"Wrap selected text\"
  (insert! \"[\" (region-string) \"]\"))
(global-set-key! \"C-c j\" 'my-wrap)

;; 3  Try different brackets. Preview again with C-c z p.
;; Replace (region-string) with (string-upcase (region-string))
;; to turn hello into [HELLO]. Change j in C-c j to try another key.
;; Use C-h k to look up a binding.

;; C-x u    Undo an edit      C-c z u  Restore the last preview
;; C-c , R  Reload saved settings. Previews only affect this session.
;; C-c W i  Open init.scm, copy your favorite code there and save.
")))
